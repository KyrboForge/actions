require "minitest/autorun"
require "yaml"
require "tmpdir"
require "open3"

workflow = YAML.load_file(File.expand_path("../.github/workflows/auto-merge.yml", __dir__))
script = workflow.fetch("jobs").fetch("merge").fetch("steps").last.fetch("run")
  .split("ruby <<'RUBY'\n", 2).last.split("\nRUBY", 2).first
eval(script, TOPLEVEL_BINDING, "trusted_merge_workflow.rb")

class TrustedMergeTest < Minitest::Test
  REPO = "KyrboForge/tool"
  ROOT = "repos/#{REPO}"
  HEAD = "a" * 40
  NEXT = "b" * 40
  BOT = "test-merge[bot]"
  ACTOR = "Obryko"

  class FakeApi
    attr_accessor :pr, :rules, :events, :comments, :repo, :merge_response
    attr_reader :attempts, :merges, :posts

    def initialize
      @repo = { "default_branch" => "main" }
      @pr = {
        "number" => 1, "state" => "open", "draft" => false, "auto_merge" => nil,
        "head" => { "sha" => HEAD, "repo" => { "full_name" => REPO } },
        "base" => { "ref" => "main", "repo" => { "full_name" => REPO } },
        "labels" => [{ "name" => "auto-merge" }]
      }
      @rules = [{ "type" => "required_status_checks", "parameters" => {
        "strict_required_status_checks_policy" => false,
        "required_status_checks" => [{ "context" => "External quality", "integration_id" => 999 }, { "context" => "build" }]
      } }]
      @events = [{ "id" => 1, "event" => "labeled", "label" => { "name" => "auto-merge" }, "actor" => { "login" => ACTOR } }]
      @comments = []
      @merge_response = { "merged" => true }
      @attempts, @merges, @posts = [], [], []
    end

    def get(path)
      case path
      when ROOT then @repo
      when "#{ROOT}/pulls/1" then @pr
      when "#{ROOT}/rules/branches/main" then @rules
      else raise "Unexpected GET #{path}"
      end
    end

    def all(path)
      case path
      when "#{ROOT}/issues/1/timeline?per_page=100" then @events
      when "#{ROOT}/issues/1/comments?per_page=100" then @comments
      when /#{Regexp.escape(ROOT)}\/pulls\?/ then [@pr]
      else raise "Unexpected paginated GET #{path}"
      end
    end

    def post(path, fields)
      raise "Unexpected POST #{path}" unless path == "#{ROOT}/issues/1/comments"
      @posts << fields
      comment = { "body" => fields.fetch("body"), "user" => { "login" => BOT, "type" => "Bot" } }
      @comments << comment
      comment
    end

    def merge(path, head)
      raise "Unexpected merge #{path}" unless path == "#{ROOT}/pulls/1/merge"
      raise "Changed head" unless head == @pr.dig("head", "sha")
      @attempts << head
      if @merge_response["merged"]
        @merges << head
        @pr["state"] = "closed"
      end
      @merge_response
    end
  end

  def setup
    @api = FakeApi.new
    @policy = TrustedMerge.new(@api, REPO, BOT, [ACTOR, "forgebot[bot]"])
  end

  def label(sender: ACTOR, head: HEAD, label: "auto-merge")
    @policy.handle("pull_request_target", {
      "action" => "labeled", "label" => { "name" => label }, "sender" => { "login" => sender },
      "pull_request" => { "number" => 1, "head" => { "sha" => head } }
    })
  end

  def ci(head: HEAD, conclusion: "success", repo: REPO)
    @policy.handle("workflow_run", { "workflow_run" => {
      "event" => "pull_request", "conclusion" => conclusion,
      "head_repository" => { "full_name" => repo }, "head_sha" => head, "head_branch" => "feature"
    } })
  end

  def retry_event(event = "push", ref = "refs/heads/main")
    @policy.handle(event, { "ref" => ref, "repository" => { "default_branch" => "main" } })
  end

  def defer
    @api.merge_response = { "merged" => false, "deferred" => true }
  end

  def allow
    @api.merge_response = { "merged" => true }
  end

  def test_arbitrary_required_checks_are_delegated_to_github
    label
    assert_equal [HEAD], @api.merges
    assert_equal 1, @api.posts.size
    label
    assert_equal [HEAD], @api.attempts
  end

  def test_pending_checks_and_reviews_defer_then_retry_on_any_pr_workflow_completion
    defer
    label
    assert_equal [HEAD], @api.attempts
    assert_empty @api.merges
    ci
    assert_empty @api.merges
    allow
    ci(conclusion: "failure")
    assert_equal [HEAD], @api.merges
    assert_equal 1, @api.posts.size
  end

  def test_no_required_checks_fails_closed
    [[], [{ "type" => "required_status_checks", "parameters" => { "required_status_checks" => [] } }]].each do |rules|
      @api.rules = rules
      label
    end
    assert_empty @api.posts
    assert_empty @api.attempts
  end

  def test_github_decides_strictness_and_behind_state_without_branch_updates
    @api.pr["mergeable_state"] = "behind"
    @api.rules.first["parameters"]["strict_required_status_checks_policy"] = true
    defer
    label
    assert_empty @api.merges
    @api.rules.first["parameters"]["strict_required_status_checks_policy"] = false
    allow
    retry_event
    assert_equal [HEAD], @api.merges
  end

  def test_github_refusal_never_bypassed
    defer
    @api.pr["mergeable"] = false
    @api.pr["mergeable_state"] = "dirty"
    label
    assert_equal [HEAD], @api.attempts
    assert_empty @api.merges
  end

  def test_unauthorized_label_and_wrong_label_do_nothing
    label(sender: "stranger")
    label(label: "dependencies")
    ci
    assert_empty @api.posts
    assert_empty @api.attempts
  end

  def test_latest_label_actor_must_be_authorized
    @api.events.last["actor"]["login"] = "stranger"
    label
    assert_empty @api.posts
    assert_empty @api.attempts
  end

  def test_head_change_requires_fresh_approval_even_after_merge_commit
    defer
    label
    @api.pr["head"]["sha"] = NEXT
    allow
    ci
    ci(head: NEXT)
    retry_event
    assert_equal [HEAD], @api.attempts
    assert_empty @api.merges
  end

  def test_label_removal_reapplication_requires_fresh_marker
    defer
    label
    @api.pr["labels"] = []
    ci
    @api.pr["labels"] = [{ "name" => "auto-merge" }]
    @api.events << { "id" => 2, "event" => "unlabeled", "label" => { "name" => "auto-merge" } }
    @api.events << { "id" => 3, "event" => "labeled", "label" => { "name" => "auto-merge" }, "actor" => { "login" => ACTOR } }
    allow
    ci
    assert_equal [HEAD], @api.attempts
    label
    assert_equal [HEAD], @api.merges
    assert_equal 2, @api.posts.size
  end

  def test_block_draft_fork_and_existing_native_request
    @api.pr["labels"] << { "name" => "do-not-merge" }
    label
    @api.pr["labels"].pop
    @api.pr["draft"] = true
    label
    @api.pr["draft"] = false
    @api.pr["head"]["repo"]["full_name"] = "fork/tool"
    label
    @api.pr["head"]["repo"]["full_name"] = REPO
    @api.pr["auto_merge"] = {}
    label
    assert_empty @api.posts
    assert_empty @api.attempts
  end

  def test_stacked_pr_never_merges_into_parent_branch
    @api.pr["base"]["ref"] = "feature/parent"
    label
    ci
    retry_event
    assert_empty @api.posts
    assert_empty @api.attempts
  end

  def test_retargeted_stack_requires_fresh_approval
    @api.pr["base"]["ref"] = "feature/parent"
    label
    @api.pr["base"]["ref"] = "main"
    @api.events << { "id" => 2, "event" => "base_ref_changed", "actor" => { "login" => ACTOR } }
    ci
    retry_event
    assert_empty @api.posts
    assert_empty @api.attempts
    @api.events << { "id" => 3, "event" => "unlabeled", "label" => { "name" => "auto-merge" } }
    @api.events << { "id" => 4, "event" => "labeled", "label" => { "name" => "auto-merge" }, "actor" => { "login" => ACTOR } }
    label
    assert_equal [HEAD], @api.merges
  end

  def test_approved_pr_retargeted_to_parent_is_not_merged
    defer
    label
    @api.pr["base"]["ref"] = "feature/parent"
    @api.events << { "id" => 2, "event" => "base_ref_changed", "actor" => { "login" => ACTOR } }
    allow
    ci
    retry_event
    assert_equal [HEAD], @api.attempts
    assert_empty @api.merges
  end

  def test_human_comment_cannot_approve_merge
    defer
    label
    @api.comments.first["user"] = { "login" => ACTOR, "type" => "User" }
    allow
    ci
    assert_equal [HEAD], @api.attempts
    assert_empty @api.merges
  end

  def test_manual_retry_default_branch_only_and_wrong_repo_event
    defer
    label
    allow
    ci(repo: "fork/tool")
    retry_event("workflow_dispatch", "refs/heads/feature")
    assert_equal [HEAD], @api.attempts
    retry_event("workflow_dispatch")
    assert_equal [HEAD], @api.merges
  end

  def test_removed_required_rules_prevent_retry
    defer
    label
    @api.rules = []
    allow
    retry_event
    assert_equal [HEAD], @api.attempts
    assert_empty @api.merges
  end

  def test_unexpected_api_response_fails_closed
    @api.merge_response = { "merged" => false }
    assert_raises(RuntimeError) { label }
    assert_equal [HEAD], @api.attempts
  end

  def test_sha256_head_uses_exact_approval
    head = "a" * 64
    @api.pr["head"]["sha"] = head
    label(head: head)
    assert_equal [head], @api.merges
  end

  def test_invalid_sha_lengths_are_rejected
    [39, 41, 63, 65].each do |length|
      head = "a" * length
      @api.pr["head"]["sha"] = head
      label(head: head)
    end
    assert_empty @api.posts
    assert_empty @api.attempts
  end

  def test_merge_transport_uses_sha_and_defers_only_expected_http_errors
    Dir.mktmpdir do |dir|
      gh = File.join(dir, "gh")
      File.write(gh, <<~'SH')
        #!/usr/bin/env bash
        set -eu
        [[ "$*" == *"--include"* && "$*" == *"sha=$EXPECTED_HEAD"* && "$*" == *"merge_method=squash"* ]] || exit 99
        if [[ "$MODE" == success ]]; then
          printf 'HTTP/2.0 200 OK\r\nContent-Type: application/json\r\n\r\n{"merged":true}\n'
        elif [[ "$MODE" == transport ]]; then
          printf 'gh: connection reset\n' >&2
          exit 1
        else
          printf 'HTTP/2.0 %s Error\r\nContent-Type: application/json\r\nX-Secret: never-log-header\r\n\r\n' "$MODE"
          printf '{"message":"GitHub rejected merge\\n::error:: %s"}\n' "$GH_TOKEN"
          # The transport status must come from the HTTP status line, not stderr.
          printf 'gh: misleading error (HTTP 405)\n' >&2
          exit 1
        fi
      SH
      File.chmod(0o755, gh)
      old = ENV.to_h
      begin
        ENV["PATH"] = "#{dir}:#{ENV.fetch("PATH")}"
        ENV["EXPECTED_HEAD"] = HEAD
        ENV["GH_TOKEN"] = "test-sensitive-token"
        client = GitHub.new
        ENV["MODE"] = "success"
        assert_equal({ "merged" => true }, client.merge("#{ROOT}/pulls/1/merge", HEAD))
        %w[405 409 429 502 503 504].each do |code|
          ENV["MODE"] = code
          out, = capture_io do
            assert_equal({ "merged" => false, "deferred" => true }, client.merge("#{ROOT}/pulls/1/merge", HEAD))
          end
          assert_includes out, "HTTP #{code}"
          assert_includes out, "GitHub rejected merge"
          assert_includes out, "[REDACTED]"
          refute_includes out, ENV["GH_TOKEN"]
          refute_includes out, "never-log-header"
          assert_equal 1, out.lines.length
        end
        %w[401 403 404 422 500].each do |code|
          ENV["MODE"] = code
          error = assert_raises(RuntimeError) { client.merge("#{ROOT}/pulls/1/merge", HEAD) }
          assert_includes error.message, "HTTP #{code}"
          assert_includes error.message, "GitHub rejected merge"
          refute_includes error.message, ENV["GH_TOKEN"]
          refute_includes error.message, "never-log-header"
        end
        ENV["MODE"] = "transport"
        error = assert_raises(RuntimeError) { client.merge("#{ROOT}/pulls/1/merge", HEAD) }
        assert_includes error.message, "HTTP unknown"
        assert_includes error.message, "connection reset"
      ensure
        ENV.replace(old)
      end
    end
  end
end
