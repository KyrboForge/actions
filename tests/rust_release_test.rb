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
