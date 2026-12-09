require "minitest/autorun"
require "yaml"
require "json"
require "open3"
require "tmpdir"

class NativeWorkflowTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  def read(path)
    YAML.load_file(File.join(ROOT, path))
  end

  def test_native_ci_uses_local_revision_and_cache_scope
    workflow = read(".github/workflows/rust-ci.yml")
    steps = workflow.dig("jobs", "test", "steps")
    setup = steps.find { |step| step["uses"] == "$/setup-rust" }
    runner = steps.find { |step| step["uses"] == "$/test-rust" }
    compiler = steps.find { |step| step["uses"] == "$/setup-sccache" }
    assert_equal "inputs.compiler-cache", compiler.fetch("if")
    assert_equal "${{ inputs.cache-policy }}", compiler.dig("with", "cache-policy")
    assert_includes compiler.dig("with", "scope"), "needs.routes.outputs.ci"
    assert_equal "native-debug", setup.dig("with", "shared-cache-key")
    assert_includes setup.dig("with", "cache-key"), "needs.routes.outputs.ci"
    assert_equal "${{ inputs.cache-policy }}", setup.dig("with", "cache-policy")
    assert_equal "${{ inputs.test-runner }}", runner.dig("with", "runner")
    assert_equal "inputs.verify-build", steps.find { |step| step["run"] == "cargo build --locked" }.fetch("if")
  end

  def test_integration_and_warmer_share_native_workflow
    integration = read(".github/workflows/rust-integration.yml").dig("jobs", "test")
    warmer = read(".github/workflows/rust-cache-warm.yml").dig("jobs", "warm")
    [integration, warmer].each do |job|
      assert_equal "./.github/workflows/rust-ci.yml", job.fetch("uses")
      assert_equal "trusted", job.dig("with", "cache-policy")
      assert_equal "${{ inputs.compiler-cache }}", job.dig("with", "compiler-cache")
      assert_equal false, job.dig("with", "quality")
    end
    assert_equal "guard", warmer.fetch("needs")
  end

  def resolve_routes(ci, release, overrides)
    script = read(".github/workflows/rust-runner-routing.yml").dig("jobs", "resolve", "steps").first.fetch("run")
    Dir.mktmpdir do |dir|
      output = File.join(dir, "outputs")
      _, error, status = Open3.capture3({"CI_ROUTES" => ci, "RELEASE_ROUTES" => release, "OVERRIDES" => overrides, "GITHUB_OUTPUT" => output}, "bash", "-c", script)
      return [nil, error] unless status.success?
      return [File.readlines(output, chomp: true).to_h { |line| key, value = line.split("=", 2); [key, JSON.parse(value)] }, error]
    end
  end

  def test_runner_routes_preserve_defaults_and_precedence
    routes, error = resolve_routes("{}", "{}", "{}")
    assert routes, error
    assert_empty routes.fetch("ci")
    assert_equal 6, routes.fetch("release").size
    assert_equal "macos-15-intel", routes.dig("release", "x86_64-apple-darwin")
    routes, error = resolve_routes('{"macos-15-intel":"macos-15-large","macos-15":"custom-arm"}',
      '{"aarch64-apple-darwin":"release-arm"}', '{"macos-15-intel":"explicit-ci","aarch64-apple-darwin":"explicit-release"}')
    assert routes, error
    assert_equal "explicit-ci", routes.dig("ci", "macos-15-intel")
    assert_equal "macos-15-large", routes.dig("release", "x86_64-apple-darwin")
    assert_equal "explicit-release", routes.dig("release", "aarch64-apple-darwin")
  end

  def test_runner_routes_fail_closed_on_invalid_maps
    ["[]", "null", '{"macos-15":[]}', '{"macos-15":""}', '{"macos-15":"invalid runner"}', "not-json"].each do |bad|
      routes, _ = resolve_routes(bad, "{}", "{}")
      assert_nil routes, bad
      routes, _ = resolve_routes("{}", bad, "{}")
      assert_nil routes, bad
      routes, _ = resolve_routes("{}", "{}", bad)
      assert_nil routes, bad
    end
  end

  def test_shared_scope_includes_extra_key
    step = read("setup-rust/action.yml").dig("runs", "steps").find { |s| s["id"] == "rust-cache" }
    assert_includes step.dig("with", "shared-key"), "inputs.cache-key"
    assert_includes step.dig("with", "shared-key"), "inputs.shared-cache-key"
  end
end
