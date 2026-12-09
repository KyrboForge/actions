require "minitest/autorun"
require "tmpdir"
require "open3"
require "yaml"
require "digest"
require "fileutils"

class RustReleaseTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def script(action)
    YAML.load_file(File.join(ROOT, action, "action.yml")).fetch("runs").fetch("steps").find { |s| s.key?("run") }.fetch("run")
  end

  def verify_assets
    Dir.mktmpdir do |dir|
      archive = File.join(dir, "tool.tar.gz")
      File.write(archive, "fixture")
      manifest = archive + ".sha256"
      File.write(manifest, "#{Digest::SHA256.file(archive).hexdigest}  tool.tar.gz\n")
      yield dir, archive, manifest
    end
  end

  def run_verify(dir, count = "1")
    Open3.capture3({"DIRECTORY" => dir, "COUNT" => count}, "bash", "-c", script("verify-release-assets"))
  end

  def run_build(package: "", test: "false", manifest: "", features: "", all: "false", no_default: "false")
    Dir.mktmpdir do |dir|
      calls = File.join(dir, "calls")
      %w[rustup cargo].each do |command|
        path = File.join(dir, command)
        File.write(path, "#!/usr/bin/env bash\nprintf '#{command}:%s\\n' \"$*\" >> \"$CALLS\"\n")
        FileUtils.chmod(0o755, path)
      end

      env = {
        "BINARY" => "rust-ci-smoke",
        "TARGET" => "aarch64-apple-darwin",
        "PACKAGE" => package,
        "MANIFEST" => manifest,
        "FEATURES" => features,
        "ALL_FEATURES" => all,
        "NO_DEFAULT_FEATURES" => no_default,
        "RUN_TESTS" => test,
        "CALLS" => calls,
        "PATH" => "#{dir}:#{ENV.fetch("PATH")}"
      }
      _, stderr, status = Open3.capture3(env, "bash", "-c", script("build-rust-binary"))
      [status, stderr, File.exist?(calls) ? File.readlines(calls, chomp: true) : []]
    end
  end

  def test_valid_assets
    verify_assets { |dir, _, _| assert run_verify(dir).last.success? }
  end

  def test_wrong_checksum
    verify_assets do |dir, archive, _|
      File.write(archive, "changed")
      refute run_verify(dir).last.success?
    end
  end

  def test_wrong_filename
    verify_assets do |dir, _, manifest|
      File.write(manifest, File.read(manifest).sub("tool.tar.gz", "other.tar.gz"))
      refute run_verify(dir).last.success?
    end
  end

  def test_missing_and_unexpected_assets
    verify_assets do |dir, _, manifest|
      File.write(File.join(dir, "extra.txt"), "extra")
      refute run_verify(dir).last.success?
      File.delete(File.join(dir, "extra.txt"))
      refute run_verify(dir, "2").last.success?
      File.delete(manifest)
      refute run_verify(dir).last.success?
    end
  end

  def test_symlink_rejected
    verify_assets do |dir, archive, _|
      File.rename(archive, archive + ".backup")
      File.symlink(archive + ".backup", archive)
      refute run_verify(dir).last.success?
    end
  end

  def test_build_without_optional_package
    status, stderr, calls = run_build
    assert status.success?, stderr
    assert_equal [
      "rustup:target add aarch64-apple-darwin",
      "cargo:build --locked --release --target aarch64-apple-darwin --bin rust-ci-smoke"
    ], calls
  end

  def test_build_with_optional_package_and_tests
    status, stderr, calls = run_build(package: "fixture-package", test: "true")
    assert status.success?, stderr
    assert_equal [
      "rustup:target add aarch64-apple-darwin",
      "cargo:test --locked --all-targets --package fixture-package",
      "cargo:build --locked --release --target aarch64-apple-darwin --bin rust-ci-smoke --package fixture-package"
    ], calls
  end

  def test_build_uses_the_same_graph_flags_for_tests_and_binary
    status, stderr, calls = run_build(package: "fixture-package", test: "true", manifest: "app/Cargo.toml",
                                     features: "foo,bar dep?/feature", all: "true", no_default: "true")
    assert status.success?, stderr
    flags = "--package fixture-package --manifest-path app/Cargo.toml --features foo,bar dep?/feature --all-features --no-default-features"
    assert_equal [
      "rustup:target add aarch64-apple-darwin",
      "cargo:test --locked --all-targets #{flags}",
      "cargo:build --locked --release --target aarch64-apple-darwin --bin rust-ci-smoke #{flags}"
    ], calls
  end

  def test_build_rejects_bad_graph_inputs_before_running_tools
    [run_build(features: "foo --no-default-features"), run_build(manifest: "../Cargo.toml"), run_build(package: "--workspace")].each do |status, _, calls|
      refute status.success?
      assert_empty calls
    end
  end

  def test_release_actions_have_valid_metadata_and_bash_syntax
    %w[validate-rust-release build-rust-binary package-rust-binary generate-third-party-notices publish-rust-crate verify-release-assets github-release].each do |action|
      data = YAML.load_file(File.join(ROOT, action, "action.yml"))
      assert_equal "composite", data.dig("runs", "using")
      data.dig("runs", "steps").select { |step| step["shell"] == "bash" }.each do |step|
        _, error, status = Open3.capture3("bash", "-n", stdin_data: step.fetch("run"))
        assert status.success?, error
      end
    end
  end

  def test_workflow_uses_matching_graph_and_propagates_validated_notice_file
    workflow = YAML.load_file(File.join(ROOT, ".github/workflows/rust-release.yml"))
    assert_equal({"contents" => "read"}, workflow.fetch("permissions"))
    steps = workflow.dig("jobs", "build", "steps")
    names = %w[setup-rust build-rust-binary generate-third-party-notices package-rust-binary]
    siblings = steps.select { |step| step.fetch("uses", "").start_with?("$/") }
    assert_equal names.map { |name| "$/#{name}" }, siblings.map { |step| step.fetch("uses") }
    setup, build, notices, package = siblings
    %w[binary target package features all-features no-default-features].each do |input|
      assert_equal build.dig("with", input), notices.dig("with", input)
    end
    assert_equal "${{ inputs.manifest-path }}", build.dig("with", "manifest-path")
    assert_equal "${{ inputs.manifest-path || 'Cargo.toml' }}", notices.dig("with", "manifest-path")
    assert_equal "!inputs.warm-cache-only && inputs.third-party-notices != 'off'", notices.fetch("if")
    assert_equal "!inputs.warm-cache-only", package.fetch("if")
    upload = steps.find { |step| step.fetch("uses", "").start_with?("actions/upload-artifact@") }
    assert_equal "!inputs.warm-cache-only", upload.fetch("if")
    assert_includes setup.dig("with", "cache"), "github.ref_type == 'tag'"
    assert_includes setup.dig("with", "cache"), "inputs.manifest-path == 'Cargo.toml'"
    assert_equal "${{ inputs.warm-cache-only && 'trusted' || 'restore-only' }}", setup.dig("with", "cache-policy")
    %w[matrix.target matrix.runner needs.routes.outputs.release inputs.binary inputs.package inputs.features inputs.all-features inputs.no-default-features].each do |key|
      assert_includes setup.dig("with", "shared-cache-key"), key
    end
    refute notices["continue-on-error"]
    assert_equal "${{ steps.notices.outputs.file }}", package.dig("with", "third-party-notices-file")
  end

  def test_release_warmup_guard_rejects_untrusted_events_and_nested_manifests
    workflow = YAML.load_file(File.join(ROOT, ".github/workflows/rust-release.yml"))
    guard = workflow.dig("jobs", "build", "steps").first
    assert_equal "inputs.warm-cache-only", guard.fetch("if")
    env = {"DEFAULT_BRANCH" => "main", "EVENT" => "workflow_dispatch", "REF" => "refs/heads/main", "MANIFEST" => ""}
    [["push", "refs/heads/main", "Cargo.toml", true],
     ["schedule", "refs/heads/main", "", true],
     ["workflow_dispatch", "refs/heads/main", "", true],
     ["pull_request", "refs/pull/42/merge", "", false],
     ["pull_request_target", "refs/heads/main", "", false],
     ["workflow_run", "refs/heads/main", "", false],
     ["push", "refs/tags/v1.0.0", "", false],
     ["workflow_dispatch", "refs/heads/feature", "", false],
     ["workflow_dispatch", "refs/heads/main", "app/Cargo.toml", false]].each do |event, ref, manifest, expected|
      _, _, status = Open3.capture3(env.merge("EVENT" => event, "REF" => ref, "MANIFEST" => manifest), "bash", "-c", guard.fetch("run"))
      assert_equal expected, status.success?, [event, ref, manifest].inspect
    end
  end

  def test_ci_smokes_the_reusable_workflow_with_distinct_artifacts_and_read_only_permissions
    jobs = YAML.load_file(File.join(ROOT, ".github/workflows/ci.yml")).fetch("jobs")
    calls = %w[release-smoke-off release-smoke-required].map { |name| jobs.fetch(name) }
    assert_equal ["./.github/workflows/rust-release.yml"], calls.map { |job| job.fetch("uses") }.uniq
    assert_equal %w[release-smoke-off release-smoke-required], calls.map { |job| job.dig("with", "asset-prefix") }
    assert_equal [nil, "required"], calls.map { |job| job.dig("with", "third-party-notices") }
    calls.each { |job| refute job.key?("secrets") || job.key?("permissions") }
    assert_equal %w[release-smoke-off release-smoke-required], jobs.fetch("verify-release-smoke").fetch("needs")
    assert_includes jobs.dig("ci-gate", "needs"), "verify-release-smoke"
  end
end
