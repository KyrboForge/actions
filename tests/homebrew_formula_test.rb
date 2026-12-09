require "minitest/autorun"
require "tmpdir"
require "open3"
require "yaml"

class HomebrewFormulaTest < Minitest::Test
  WORKFLOW = File.expand_path("../.github/workflows/update-homebrew-tap.yml", __dir__)
  SCRIPT = YAML.load_file(WORKFLOW).fetch("jobs").fetch("update").fetch("steps").first.fetch("run")
    .split("ruby <<'RUBY'\n", 2).last.split("\nRUBY", 2).first
  SHA = "a" * 64

  def run_update(old_tag, tag, old_sha: SHA)
    Dir.mktmpdir do |dir|
      Dir.mkdir(File.join(dir, "Formula"))
      path = File.join(dir, "Formula", "tool.rb")
      url = "https://github.com/KyrboForge/tool/releases/download"
      if old_tag
        File.write(path, <<~FORMULA)
          class Tool < Formula
            desc "Tool"
            homepage "https://github.com/KyrboForge/tool"
            if Hardware::CPU.arm?
              url "#{url}/#{old_tag}/arm.tar.gz"
              sha256 "#{old_sha}"
            else
              url "#{url}/#{old_tag}/intel.tar.gz"
              sha256 "#{old_sha}"
            end
            depends_on :macos
          end
        FORMULA
      end
      output = File.join(dir, "output")
      env = {
        "PACKAGE" => "tool", "TAG" => tag, "UPSTREAM" => "KyrboForge/tool",
        "DESCRIPTION" => "Tool", "BINARY" => "tool", "ARM_SHA" => SHA, "INTEL_SHA" => SHA,
        "ARM_URL" => "#{url}/#{tag}/arm.tar.gz", "INTEL_URL" => "#{url}/#{tag}/intel.tar.gz",
        "GITHUB_OUTPUT" => output
      }
      before = File.exist?(path) ? File.read(path) : nil
      stdout, stderr, status = Open3.capture3(env, "ruby", "-e", SCRIPT, chdir: dir)
      after = File.exist?(path) ? File.read(path) : nil
      [status.success?, File.exist?(output) ? File.read(output) : "", before, after, stdout + stderr]
    end
  end

  def test_prerelease_creation_and_upgrade
    [nil, "v0.1.0-alpha.4"].each do |old|
      ok, out, _, after, logs = run_update(old, "v0.1.0-alpha.5")
      assert ok, logs
      assert_includes out, "changed=true"
      assert_includes after, "/releases/download/v0.1.0-alpha.5/"
      refute_match(/^  version /, after)
    end
  end

  def test_stable_promotion_and_upgrade
    [["v0.1.0-rc.1", "v0.1.0"], ["v0.1.0", "v0.2.0"]].each do |old, tag|
      ok, out, _, after, logs = run_update(old, tag)
      assert ok, logs
      assert_includes out, "changed=true"
      assert_includes after, "/releases/download/#{tag}/"
      refute_match(/^  version /, after)
    end
  end

  def test_stable_formula_rejects_even_newer_prerelease
    ok, out, before, after, logs = run_update("v0.1.0", "v0.2.0-alpha.1")
    assert ok, logs
    assert_includes out, "changed=false"
    assert_equal before, after
  end

  def test_same_version_noop
    ok, out, before, after, logs = run_update("v0.1.0", "v0.1.0")
    assert ok, logs
    assert_includes out, "changed=false"
    assert_equal before, after
  end

  def test_downgrade_and_changed_assets_are_rejected
    [["v0.2.0", "v0.1.0", SHA], ["v0.1.0", "v0.1.0", "b" * 64]].each do |old, tag, sha|
      ok, _, before, after, _ = run_update(old, tag, old_sha: sha)
      refute ok
      assert_equal before, after
    end
  end
end


# Exercise the exact workflow step against a fake gh CLI. No real API writes.
class HomebrewAutoMergeTest < Minitest::Test
  WORKFLOW = YAML.load_file(File.expand_path("../.github/workflows/update-homebrew-tap.yml", __dir__))
  STEP = WORKFLOW.fetch("jobs").fetch("update").fetch("steps").find { |step| step["name"] == "Enable safe native auto-merge" }
  HEAD = "a" * 40
  RULE = {
    "type" => "required_status_checks",
    "parameters" => {
      "strict_required_status_checks_policy" => true,
      "required_status_checks" => [{ "context" => "External quality", "integration_id" => 999 }]
    }
  }.freeze
  PR = {
    "number" => 7, "state" => "OPEN", "isDraft" => false, "isCrossRepository" => false,
    "baseRefName" => "main", "headRefName" => "release/tool-v1.2.3",
    "headRefOid" => HEAD, "autoMergeRequest" => nil
  }.freeze

  def attempt(rules: [RULE], pr: PR, files: "Formula/tool.rb", enabled: "true", rule_failure: "false")
    require "json"
    Dir.mktmpdir do |dir|
      log = File.join(dir, "merge")
      gh = File.join(dir, "gh")
      File.write(gh, <<~'SH')
        #!/usr/bin/env bash
        set -eu
        case "$*" in
          'api repos/KyrboForge/homebrew-tap/rules/branches/main')
            [[ "$RULE_FAILURE" != true ]] || exit 1
            printf '%s\n' "$RULES" ;;
          'api repos/KyrboForge/homebrew-tap --jq .allow_auto_merge')
            printf '%s\n' "$AUTO_ENABLED" ;;
          'pr view '*)
            printf '%s\n' "$DETAILS" ;;
          'api --paginate repos/KyrboForge/homebrew-tap/pulls/7/files --jq .[].filename')
            printf '%s\n' "$FILES" ;;
          'pr merge '*)
            printf '%s\n' "$*" > "$MERGE_LOG" ;;
          *)
            echo "Unexpected gh call: $*" >&2
            exit 1 ;;
        esac
      SH
      File.chmod(0o755, gh)
      env = {
        "PATH" => "#{dir}:#{ENV.fetch("PATH")}",
        "TAP" => "KyrboForge/homebrew-tap", "PACKAGE" => "tool", "TAG" => "v1.2.3",
        "PR" => "https://github.com/KyrboForge/homebrew-tap/pull/7", "EXPECTED_HEAD" => HEAD,
        "RULES" => JSON.generate(rules), "DETAILS" => JSON.generate(pr),
        "FILES" => files, "AUTO_ENABLED" => enabled, "RULE_FAILURE" => rule_failure,
        "MERGE_LOG" => log
      }
      out, err, status = Open3.capture3(env, "bash", "-c", STEP.fetch("run"))
      [status.success?, File.exist?(log) ? File.read(log).strip : nil, out + err]
    end
  end

  def test_valid_release_pr_requests_native_squash_merge_with_exact_head
    ok, merge, log = attempt
    assert ok, log
    assert_equal "pr merge 7 --repo KyrboForge/homebrew-tap --auto --squash --match-head-commit #{HEAD}", merge
  end

  def test_loose_required_gate_requests_native_merge
    rules = [RULE.merge("parameters" => RULE["parameters"].merge("strict_required_status_checks_policy" => false))]
    ok, merge, log = attempt(rules: rules)
    assert ok, log
    assert_equal "pr merge 7 --repo KyrboForge/homebrew-tap --auto --squash --match-head-commit #{HEAD}", merge
  end

  def test_missing_or_empty_required_checks_never_requests_merge
    [
      [],
      [RULE.merge("parameters" => RULE["parameters"].merge("required_status_checks" => []))]
    ].each do |rules|
      ok, merge, log = attempt(rules: rules)
      assert ok, log
      assert_nil merge
      assert_includes log, "Auto-merge not enabled"
    end
    ok, merge, = attempt(rule_failure: "true")
    assert ok
    assert_nil merge
  end

  def test_any_required_check_name_and_source_is_accepted
    rules = [RULE.merge("parameters" => RULE["parameters"].merge("required_status_checks" => [{ "context" => "build" }]))]
    ok, merge, log = attempt(rules: rules)
    assert ok, log
    assert_equal "pr merge 7 --repo KyrboForge/homebrew-tap --auto --squash --match-head-commit #{HEAD}", merge
  end

  def test_disabled_repo_or_existing_request
    ok, merge, = attempt(enabled: "false")
    assert ok
    assert_nil merge
    ok, merge, = attempt(pr: PR.merge("autoMergeRequest" => { "enabledAt" => "now" }))
    assert ok
    assert_nil merge
  end

  def test_unexpected_head_draft_fork_or_extra_file_is_rejected
    [
      { "headRefOid" => "b" * 40 },
      { "isDraft" => true },
      { "isCrossRepository" => true },
      { "baseRefName" => "other" },
      { "headRefName" => "other" }
    ].each do |change|
      ok, merge, = attempt(pr: PR.merge(change))
      refute ok
      assert_nil merge
    end
    ok, merge, = attempt(files: "Formula/tool.rb\n.github/workflows/ci.yml")
    refute ok
    assert_nil merge
  end
end
