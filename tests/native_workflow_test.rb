require "minitest/autorun"
require "yaml"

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
    assert_includes compiler.dig("with", "scope"), "inputs.runner-overrides"
    assert_equal "native-debug", setup.dig("with", "shared-cache-key")
    assert_includes setup.dig("with", "cache-key"), "inputs.runner-overrides"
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

  def test_shared_scope_includes_extra_key
    step = read("setup-rust/action.yml").dig("runs", "steps").find { |s| s["id"] == "rust-cache" }
    assert_includes step.dig("with", "shared-key"), "inputs.cache-key"
    assert_includes step.dig("with", "shared-key"), "inputs.shared-cache-key"
  end
end
