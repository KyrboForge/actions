require "minitest/autorun"
require "yaml"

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
    attr_accessor :pr, :rules, :events, :comments, :checks, :repo, :merge_response
    attr_reader :merges, :posts

    def initialize
      @repo = { "default_branch" => "main" }
      @pr = {
        "number" => 1, "state" => "open", "draft" => false, "auto_merge" => nil,
        "head" => { "sha" => HEAD, "repo" => { "full_name" => REPO } },
        "base" => { "ref" => "main", "repo" => { "full_name" => REPO } },
        "labels" => [{ "name" => "auto-merge" }]
      }
      @rules = [{ "type" => "required_status_checks", "parameters" => {
        "strict_required_status_checks_policy" => true,
        "required_status_checks" => [{ "context" => "CI Gate", "integration_id" => 15368 }]
      } }]
      @events = [{ "id" => 1, "event" => "labeled", "label" => { "name" => "auto-merge" }, "actor" => { "login" => ACTOR } }]
      @comments = []
      @checks = [{ "name" => "CI Gate", "head_sha" => HEAD, "app" => { "id" => 15368 }, "status" => "completed", "conclusion" => "success" }]
      @merge_response = { "merged" => true }
      @merges, @posts = [], []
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
      when "#{ROOT}/commits/#{HEAD}/check-runs?check_name=CI%20Gate&filter=latest&per_page=100"
        [{ "check_runs" => @checks }]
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
      @merges << head
      @pr["state"] = "closed" if @merge_response["merged"]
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

  def test_label_with_passing_gate_merges_approved_head
    label
    assert_equal [HEAD], @api.merges
    assert_equal 1, @api.posts.size
    label
    assert_equal [HEAD], @api.merges
  end

  def test_label_before_ci_queues_head_bound_approval
    @api.checks = []
    label
    assert_equal 1, @api.posts.size
    assert_empty @api.merges
    ci(conclusion: "failure")
    assert_empty @api.merges
    @api.checks = [{ "name" => "CI Gate", "head_sha" => HEAD, "app" => { "id" => 15368 }, "status" => "completed", "conclusion" => "success" }]
    ci
    assert_equal [HEAD], @api.merges
  end

  def test_unauthorized_label_and_wrong_label_do_nothing
    label(sender: "stranger")
    label(label: "dependencies")
    ci
    assert_empty @api.posts
    assert_empty @api.merges
  end

  def test_latest_label_actor_must_be_authorized
    @api.events.last["actor"]["login"] = "stranger"
    label
    assert_empty @api.posts
    assert_empty @api.merges
  end

  def test_missing_strict_rule_or_untrusted_gate_source
    @api.rules = []
    label
    assert_empty @api.posts
    assert_empty @api.merges
    @api.rules = [{ "type" => "required_status_checks", "parameters" => {
      "strict_required_status_checks_policy" => true,
      "required_status_checks" => [{ "context" => "CI Gate" }]
    } }]
    label
    assert_empty @api.posts
    assert_empty @api.merges
  end

  def test_wrong_check_source_or_failed_gate_never_merges
    @api.checks.first["app"]["id"] = 42
    label
    assert_empty @api.merges
    @api.checks.first["app"]["id"] = 15368
    @api.checks.first["conclusion"] = "failure"
    ci
    assert_empty @api.merges
  end

  def test_head_change_invalidates_approval
    @api.checks = []
    label
    @api.pr["head"]["sha"] = NEXT
    ci
    ci(head: NEXT)
    assert_empty @api.merges
  end

  def test_label_removal_reapplication_requires_fresh_marker
    @api.checks = []
    label
    @api.pr["labels"] = []
    ci
    @api.pr["labels"] = [{ "name" => "auto-merge" }]
    @api.events << { "id" => 2, "event" => "unlabeled", "label" => { "name" => "auto-merge" } }
    @api.events << { "id" => 3, "event" => "labeled", "label" => { "name" => "auto-merge" }, "actor" => { "login" => ACTOR } }
    ci
    assert_empty @api.merges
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
    assert_empty @api.merges
  end

  def test_human_comment_cannot_approve_merge
    @api.checks = []
    label
    @api.comments.first["user"] = { "login" => ACTOR, "type" => "User" }
    ci
    assert_empty @api.merges
  end

  def test_failed_merge_is_not_retried_or_bypassed
    @api.merge_response = { "merged" => false }
    assert_raises(RuntimeError) { label }
    assert_equal [HEAD], @api.merges
  end
end
