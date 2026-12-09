require "minitest/autorun"
require "tmpdir"
require "open3"

class RustCachePolicyTest < Minitest::Test
  SCRIPT = File.expand_path("../setup-rust/cache-policy.sh", __dir__)

  def policy(mode = "auto", event: "pull_request", ref: "refs/pull/42/merge",
             enabled: "true", head: "KyrboForge/example", default_branch: "main")
    Dir.mktmpdir do |dir|
      output = File.join(dir, "outputs")
      env = {
        "POLICY" => mode, "ENABLED" => enabled, "EVENT" => event, "REF" => ref,
        "DEFAULT_BRANCH" => default_branch, "REPOSITORY" => "KyrboForge/example",
        "HEAD_REPOSITORY" => head, "GITHUB_OUTPUT" => output
      }
      _, stderr, status = Open3.capture3(env, "bash", SCRIPT)
      return [status, stderr] unless status.success?
      File.readlines(output, chomp: true).to_h { |line| line.split("=", 2) }
    end
  end

  def assert_policy(restore, save, result)
    assert_equal({"restore" => restore.to_s, "save" => save.to_s}, result)
  end

  def test_same_repository_pr_can_save_only_to_merge_ref
    assert_policy true, true, policy
    assert_policy true, true, policy("pull-request")
    assert_policy true, false, policy(ref: "refs/heads/main")
    assert_policy true, false, policy(ref: "refs/pull/42/head")
    assert_policy true, false, policy(head: "fork/example")
    assert_policy true, false, policy(head: "")
  end

  def test_default_branch_push
    assert_policy true, true, policy(event: "push", ref: "refs/heads/main")
    assert_policy true, false, policy(event: "push", ref: "refs/heads/feature")
    assert_policy true, false, policy(event: "push", ref: "refs/tags/v1.0.0")
    assert_policy true, false, policy("pull-request", event: "push", ref: "refs/heads/main")
  end

  def test_trusted_warmup
    %w[push schedule workflow_dispatch].each do |event|
      assert_policy true, true, policy("trusted", event: event, ref: "refs/heads/main")
      assert_policy true, false, policy("trusted", event: event, ref: "refs/heads/other")
    end
    assert_policy true, false, policy("trusted")
    assert_policy true, false, policy(event: "workflow_dispatch", ref: "refs/heads/main")
    assert_policy true, false, policy("trusted", event: "push", ref: "refs/heads/", default_branch: "")
  end

  def test_privileged_events_never_write
    %w[pull_request_target workflow_run repository_dispatch].each do |event|
      %w[auto trusted pull-request].each do |mode|
        assert_policy true, false, policy(mode, event: event, ref: "refs/heads/main")
      end
    end
  end

  def test_restore_only_and_disabled
    assert_policy true, false, policy("restore-only", event: "push", ref: "refs/heads/main")
    assert_policy false, false, policy("disabled")
    assert_policy false, false, policy(enabled: "false")
  end

  def test_invalid_configuration_fails
    status, stderr = policy("typo")
    refute status.success?
    assert_match(/Invalid Rust cache policy/, stderr)
    status, stderr = policy(enabled: "typo")
    refute status.success?
    assert_match(/Invalid Rust cache flag/, stderr)
  end
end
