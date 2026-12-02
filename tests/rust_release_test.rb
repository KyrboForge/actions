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

  def run_build(package: "", test: "false")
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

  def test_release_actions_have_valid_metadata_and_bash_syntax
    %w[validate-rust-release build-rust-binary package-rust-binary publish-rust-crate verify-release-assets github-release].each do |action|
      data = YAML.load_file(File.join(ROOT, action, "action.yml"))
      assert_equal "composite", data.dig("runs", "using")
      data.dig("runs", "steps").select { |step| step["shell"] == "bash" }.each do |step|
        _, error, status = Open3.capture3("bash", "-n", stdin_data: step.fetch("run"))
        assert status.success?, error
      end
    end
  end
end
