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
