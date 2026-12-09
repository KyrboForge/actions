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
  BASE = "c" * 40
  TARGET = "d" * 40
  OLD_BLOB = "1" * 40
  NEW_BLOB = "2" * 40
  OTHER_BLOB = "3" * 40
  BOT = "test-merge[bot]"
  ACTOR = "Obryko"

  class FakeApi
    attr_accessor :pr, :rules, :events, :comments, :checks, :repo, :merge_response
    attr_accessor :base_sha, :comparison_base, :commits, :trees
    attr_reader :merges, :posts, :updates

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
      @merges, @posts, @updates = [], [], []
      @base_sha = BASE
      @comparison_base = BASE
      @commits = {}
      @trees = {}
    end

    def get(path)
      case path
      when ROOT then @repo
      when "#{ROOT}/pulls/1" then @pr
      when "#{ROOT}/rules/branches/main" then @rules
      when "#{ROOT}/git/ref/heads/main" then { "object" => { "sha" => @base_sha } }
      when /#{Regexp.escape(ROOT)}\/compare\/((?:[0-9a-f]{40}|[0-9a-f]{64}))\.\.\.((?:[0-9a-f]{40}|[0-9a-f]{64}))\?per_page=1/
        { "merge_base_commit" => { "sha" => @comparison_base } }
      when /#{Regexp.escape(ROOT)}\/git\/commits\/((?:[0-9a-f]{40}|[0-9a-f]{64}))\z/
        @commits.fetch(Regexp.last_match(1), { "parents" => [] })
      when /#{Regexp.escape(ROOT)}\/git\/trees\/((?:[0-9a-f]{40}|[0-9a-f]{64}))\?recursive=1/
        @trees.fetch(Regexp.last_match(1))
      else raise "Unexpected GET #{path}"
      end
    end

    def all(path)
      case path
      when "#{ROOT}/issues/1/timeline?per_page=100" then @events
      when "#{ROOT}/issues/1/comments?per_page=100" then @comments
      when /#{Regexp.escape(ROOT)}\/commits\/(?:[0-9a-f]{40}|[0-9a-f]{64})\/check-runs\?check_name=CI%20Gate&filter=latest&per_page=100/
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

    def update_branch(path, head)
      raise "Unexpected update #{path}" unless path == "#{ROOT}/pulls/1/update-branch"
      @updates << head
      { "message" => "accepted" }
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

  def test_missing_required_rule_or_untrusted_gate_source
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

  def push
    @policy.handle("push", { "ref" => "refs/heads/main", "repository" => { "default_branch" => "main" } })
  end

  def leaf(path, sha, mode = "100644")
    { "path" => path, "sha" => sha, "mode" => mode, "type" => "blob" }
  end

  def commit_tree(commit, files, parents: [])
    @api.commits[commit] = { "tree" => { "sha" => commit }, "parents" => parents.map { |sha| { "sha" => sha } } }
    @api.trees[commit] = { "truncated" => false, "tree" => files }
  end

  def prepare_sync
    @api.base_sha = TARGET
    @api.comparison_base = BASE
    commit_tree(BASE, [leaf("a.txt", OLD_BLOB)])
    commit_tree(HEAD, [leaf("a.txt", NEW_BLOB)], parents: [BASE])
    commit_tree(TARGET, [leaf("a.txt", OLD_BLOB), leaf("unrelated.txt", OTHER_BLOB)], parents: [BASE])
    commit_tree(NEXT, [leaf("a.txt", NEW_BLOB), leaf("unrelated.txt", OTHER_BLOB)], parents: [HEAD, TARGET])
  end

  def finish_sync
    @api.pr["head"]["sha"] = NEXT
    @api.checks = [{ "name" => "CI Gate", "head_sha" => NEXT, "app" => { "id" => 15368 }, "status" => "completed", "conclusion" => "success" }]
    # The old-head comparison still has BASE as its merge base; the
    # updated head contains TARGET. Fake only this exact comparison.
    api = @api
    api.define_singleton_method(:get) do |path|
      if path == "#{ROOT}/compare/#{TARGET}...#{NEXT}?per_page=1"
        { "merge_base_commit" => { "sha" => TARGET } }
      else
        super(path)
      end
    end
    ci(head: NEXT)
  end

  def test_loose_gate_merges_approved_behind_head_without_sync
    prepare_sync
    @api.rules.first["parameters"]["strict_required_status_checks_policy"] = false
    label
    assert_equal [HEAD], @api.merges
    assert_empty @api.updates
  end

  def test_loose_gate_waits_for_ci_without_sync_on_base_push
    @api.rules.first["parameters"]["strict_required_status_checks_policy"] = false
    @api.checks = []
    label
    prepare_sync
    push
    assert_empty @api.updates
    assert_empty @api.merges
    @api.checks = [{ "name" => "CI Gate", "head_sha" => HEAD, "app" => { "id" => 15368 }, "status" => "completed", "conclusion" => "success" }]
    ci
    assert_equal [HEAD], @api.merges
  end

  def test_loose_gate_rejects_conflict
    @api.rules.first["parameters"]["strict_required_status_checks_policy"] = false
    @api.pr["mergeable"] = false
    label
    assert_empty @api.merges
    assert_empty @api.updates
  end

  def test_clean_update_carries_exact_approved_delta
    prepare_sync
    label
    assert_equal [HEAD], @api.updates
    assert_empty @api.merges
    push
    assert_equal [HEAD], @api.updates
    finish_sync
    assert_equal [NEXT], @api.merges
  end

  def test_base_push_updates_approved_branch_while_ci_pending
    @api.checks = []
    label
    assert_empty @api.updates
    prepare_sync
    push
    assert_equal [HEAD], @api.updates
  end

  def test_conflict_requires_manual_resolution
    prepare_sync
    @api.pr["mergeable"] = false
    label
    assert_empty @api.updates
    assert_empty @api.merges
  end

  def test_modified_diff_or_mode_requires_new_review
    prepare_sync
    label
    @api.trees[NEXT]["tree"][0]["mode"] = "100755"
    finish_sync
    assert_empty @api.merges
  end

  def test_unrelated_head_without_requested_parents_is_not_approved
    prepare_sync
    label
    @api.commits[NEXT]["parents"] = [{ "sha" => HEAD }]
    finish_sync
    assert_empty @api.merges
  end

  def test_truncated_tree_fails_closed
    prepare_sync
    label
    @api.trees[NEXT]["truncated"] = true
    assert_raises(RuntimeError) { finish_sync }
    assert_empty @api.merges
  end

  def test_block_after_sync_intent_prevents_merge
    prepare_sync
    label
    @api.pr["labels"] << { "name" => "do-not-merge" }
    finish_sync
    assert_empty @api.merges
  end

  def test_failed_merge_is_not_retried_or_bypassed
    @api.merge_response = { "merged" => false }
    assert_raises(RuntimeError) { label }
    assert_equal [HEAD], @api.merges
  end

  def test_sha256_head_uses_exact_approval_and_gate
    head = "a" * 64
    @api.pr["head"]["sha"] = head
    @api.base_sha = @api.comparison_base = "c" * 64
    @api.checks.first["head_sha"] = head
    label(head: head)
    assert_equal [head], @api.merges
  end

  def test_invalid_sha_lengths_are_rejected
    [39, 41, 63, 65].each do |length|
      head = "a" * length
      @api.pr["head"]["sha"] = head
      @api.checks.first["head_sha"] = head
      label(head: head)
    end
    assert_empty @api.posts
    assert_empty @api.merges
  end

  def test_sha256_clean_update_preserves_exact_delta
    old, target, next_head, base = %w[a d b c].map { |char| char * 64 }
    @api.pr["head"]["sha"] = old
    @api.base_sha = target
    @api.comparison_base = base
    commit_tree(base, [leaf("a.txt", "1" * 64)])
    commit_tree(old, [leaf("a.txt", "2" * 64)], parents: [base])
    commit_tree(target, [leaf("a.txt", "1" * 64), leaf("unrelated.txt", "3" * 64)], parents: [base])
    commit_tree(next_head, [leaf("a.txt", "2" * 64), leaf("unrelated.txt", "3" * 64)], parents: [old, target])
    label(head: old)
    assert_equal [old], @api.updates
    @api.pr["head"]["sha"] = next_head
    @api.checks.first["head_sha"] = next_head
    @api.define_singleton_method(:get) do |path|
      if path == "#{ROOT}/compare/#{target}...#{next_head}?per_page=1"
        { "merge_base_commit" => { "sha" => target } }
      else
        super(path)
      end
    end
    ci(head: next_head)
    assert_equal [next_head], @api.merges
  end
end
