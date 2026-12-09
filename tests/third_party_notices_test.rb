require "minitest/autorun"
require "tmpdir"
require "open3"
require "yaml"
require "digest"
require "fileutils"

class ThirdPartyNoticesTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  LINUX = "x86_64-unknown-linux-gnu"
  WINDOWS = "x86_64-pc-windows-msvc"

  def setup
    skip "PowerShell (pwsh) is required to exercise release actions" unless system("pwsh", "-NoProfile", "-Command", "exit 0", out: File::NULL, err: File::NULL)
    @dir = Dir.mktmpdir("notices-test-")
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir
  end

  def dependency(dir, name, license, repository = true)
    path = File.join(dir, name)
    FileUtils.mkdir_p(File.join(path, "src"))
    File.write(File.join(path, "src/lib.rs"), "")
    manifest = "[package]\nname = \"#{name}\"\nversion = \"0.2.0\"\nedition = \"2021\"\n"
    manifest += "license = \"#{license}\"\n" if license
    manifest += "repository = \"https://example.test/#{name}/v0.2.0\"\n" if repository
    manifest += "authors = [\"Fixture Author\"]\n"
    File.write(File.join(path, "Cargo.toml"), manifest)
  end

  def fixture(name = "project", license: "MIT OR Apache-2.0", mpl_source: true)
    dir = File.join(@dir, name)
    FileUtils.mkdir_p(File.join(dir, "src"))
    File.write(File.join(dir, "Cargo.toml"), <<~TOML)
      [package]
      name = "fixture"
      version = "0.1.0"
      edition = "2021"
      license = "MIT"
      [features]
      default = ["dep:dual"]
      mpl = ["dep:mpl"]
      [dependencies]
      dual = { path = "dual", optional = true }
      mpl = { path = "mpl", optional = true }
      [target.'cfg(windows)'.dependencies]
      windows-only = { path = "windows-only" }
      [dev-dependencies]
      dev-only = { path = "dev-only" }
      [build-dependencies]
      build-only = { path = "build-only" }
    TOML
    File.write(File.join(dir, "src/main.rs"), "fn main() {}\n")
    File.write(File.join(dir, "build.rs"), 'fn main() { panic!("a notice scan must not run build.rs"); }')
    dependency(dir, "dual", license)
    File.write(File.join(dir, "dual/NOTICE"), "An Apache NOTICE attribution from the fixture\n")
    dependency(dir, "mpl", "MPL-2.0", mpl_source)
    dependency(dir, "windows-only", "ISC")
    dependency(dir, "dev-only", nil)
    dependency(dir, "build-only", nil)
    _, stderr, status = Open3.capture3("cargo", "generate-lockfile", "--offline", chdir: dir)
    assert status.success?, stderr
    dir
  end

  def generate(dir, overrides = {})
    tool = ENV["CARGO_ABOUT_PATH"]
    if overrides.fetch("NOTICE_MODE", "required") != "off" && !overrides["NOTICE_FILE"]
      skip "Set CARGO_ABOUT_PATH to the pinned cargo-about executable for offline generation tests" unless tool && File.executable?(tool)
    end
    output = File.join(dir, "step-output")
    FileUtils.rm_f(output)
    env = {
      "NOTICE_MODE" => "required", "NOTICE_FILE" => "", "NOTICE_CONFIG" => "", "BINARY" => "fixture",
      "TARGET" => LINUX, "PACKAGE" => "", "MANIFEST" => "Cargo.toml", "FEATURES" => "",
      "ALL_FEATURES" => "false", "NO_DEFAULT_FEATURES" => "false", "CARGO_NET_OFFLINE" => "true",
      "RUNNER_TEMP" => @dir, "GITHUB_OUTPUT" => output
    }.merge(overrides)
    script = File.join(ROOT, "generate-third-party-notices/generate.ps1")
    args = tool ? ["-CargoAboutPath", tool] : []
    stdout, stderr, status = Open3.capture3(env, "pwsh", "-NoProfile", "-File", script, *args, chdir: dir)
    file = File.readlines(output, chomp: true).first.delete_prefix("file=") if File.file?(output)
    [status, stdout + stderr, file]
  end

  def package(dir, notice: nil, windows: false, extra: "README.md\nLICENSE")
    binary = File.join(dir, "target", LINUX, "release", windows ? "fixture.exe" : "fixture")
    FileUtils.mkdir_p(File.dirname(binary))
    File.write(binary, "#!/bin/sh\nexit 0\n")
    FileUtils.chmod(0o755, binary)
    File.write(File.join(dir, "README.md"), "Fixture README\n")
    File.write(File.join(dir, "LICENSE"), "Fixture application license\n")
    env = {"BINARY" => "fixture", "TARGET" => LINUX, "ASSET" => "fixture-0.1.0", "RUNNER_TEMP" => @dir,
           "SMOKE_VERSION" => "true", "CHECKSUM" => "true", "EXTRA_FILES" => extra, "NOTICE_FILE" => notice || ""}
    action = YAML.load_file(File.join(ROOT, "package-rust-binary/action.yml"))
    script = action.dig("runs", "steps", 0, "run")
    script = "Set-Variable IsWindows -Value $true -Force\n" + script if windows
    path = File.join(dir, "package.ps1")
    File.write(path, script)
    stdout, stderr, status = Open3.capture3(env, "pwsh", "-NoProfile", "-File", path, chdir: dir)
    [status, stdout + stderr, File.join(dir, "dist/fixture-0.1.0.#{windows ? 'zip' : 'tar.gz'}")]
  end

  def assert_package(archive, expected)
    zip = archive.end_with?(".zip")
    command = zip ? ["unzip", "-Z1", archive] : ["tar", "-tzf", archive]
    output, stderr, status = Open3.capture3(*command)
    assert status.success?, stderr
    names = output.lines.map { |line| line.strip.delete_prefix("./") }.reject(&:empty?)
    assert_equal expected.keys.sort, names.sort
    expected.each do |name, content|
      command = zip ? ["unzip", "-p", archive, name] : ["tar", "-xOzf", archive, "./#{name}"]
      output, stderr, status = Open3.capture3(*command)
      assert status.success?, stderr
      assert_equal content, output.b
    end
    assert_equal "#{Digest::SHA256.file(archive).hexdigest}  #{File.basename(archive)}\n", File.binread(archive + ".sha256")
  end

  def test_default_or_choice_and_offline_determinism
    dir = fixture
    other = fixture("other-checkout")
    files = [dir, dir, other].map do |project|
      status, log, path = generate(project)
      assert status.success?, log
      File.binread(path)
    end
    assert_equal [files[0]] * 3, files
    text = files[0].force_encoding("UTF-8")
    assert_includes text, "# Third-party notices for fixture"
    assert_includes text, "## License: Apache-2.0"
    assert_includes text, "`dual 0.2.0` (declared: MIT OR Apache-2.0)"
    assert_includes text, "Fixture Author"
    assert_includes text, "An Apache NOTICE attribution from the fixture"
    assert_includes text, "https://example.test/dual/v0.2.0"
    %w[windows-only dev-only build-only MPL-2.0].each { |name| refute_includes text, name }
    refute_includes text, "## License: MIT"
    refute_includes text, @dir
  end

  def test_target_features_and_mpl_source
    dir = fixture
    status, log, file = generate(dir, "TARGET" => WINDOWS, "FEATURES" => "mpl", "NO_DEFAULT_FEATURES" => "true")
    assert status.success?, log
    text = File.read(file, encoding: "UTF-8")
    assert_includes text, "## License: MPL-2.0"
    assert_includes text, "[MPL Source Code Form](<https://example.test/mpl/v0.2.0>)"
    assert_includes text, "3.2. Distribution of Executable Form"
    assert_includes text, "`windows-only 0.2.0`"
    refute_includes text, "`dual 0.2.0`"

    status, log, file = generate(dir, "ALL_FEATURES" => "true")
    assert status.success?, log
    text = File.read(file, encoding: "UTF-8")
    assert_includes text, "`dual 0.2.0`"
    assert_includes text, "`mpl 0.2.0`"
    refute_includes text, "windows-only"

    status, log, file = generate(dir, "FEATURES" => "mpl default", "NO_DEFAULT_FEATURES" => "true")
    assert status.success?, log
    text = File.read(file, encoding: "UTF-8")
    assert_includes text, "`dual 0.2.0`"
    assert_includes text, "`mpl 0.2.0`"
  end

  def test_required_fails_closed_for_missing_or_unaccepted_license
    [nil, "AGPL-3.0-only"].each_with_index do |license, index|
      dir = fixture("bad-dependency-#{index}", license: license)
      status, log, file = generate(dir)
      refute status.success?, log
      assert_includes log, "cargo-about could not resolve the release licenses"
      assert_nil file
      refute File.exist?(File.join(dir, "dist"))
    end
  end

  def test_missing_mpl_source_fails_closed
    dir = fixture(mpl_source: false)
    status, log, file = generate(dir, "FEATURES" => "mpl")
    refute status.success?, log
    assert_includes log, "MPL-2.0 source location missing for mpl 0.2.0"
    assert_nil file
  end

  def test_optional_failure_and_off_mode_leave_legacy_archive_inventory
    dir = fixture(license: nil)
    status, log, file = generate(dir, "NOTICE_MODE" => "optional")
    assert status.success?, log
    assert_includes log, "::warning::"
    assert_nil file
    off, log, file = generate(dir, "NOTICE_MODE" => "off", "MANIFEST" => "missing.toml")
    assert off.success?, log
    assert_nil file
    status, log, archive = package(dir)
    assert status.success?, log
    assert_package archive, "fixture" => "#!/bin/sh\nexit 0\n", "README.md" => "Fixture README\n", "LICENSE" => "Fixture application license\n"
  end

  def test_notice_archives_and_post_archive_checksums
    dir = fixture
    status, log, notice = generate(dir, "FEATURES" => "mpl")
    assert status.success?, log
    [false, true].each do |windows|
      status, log, archive = package(dir, notice: notice, windows: windows)
      assert status.success?, log
      assert_package archive, (windows ? "fixture.exe" : "fixture") => "#!/bin/sh\nexit 0\n",
        "README.md" => "Fixture README\n", "LICENSE" => "Fixture application license\n", "THIRD_PARTY_NOTICES.md" => File.binread(notice)
    end
  end

  def test_required_rejects_pre_generated_notice_and_produces_no_package
    dir = fixture
    # Matching heading plus a placeholder body would otherwise pass while omitting every dependency.
    File.write(File.join(dir, "manual.md"), "# Third-party notices for fixture\n\nplaceholder\n")
    status, log, file = generate(dir, "NOTICE_FILE" => "manual.md")
    refute status.success?, log
    assert_includes log, "third-party-notices-file is not supported with required notices"
    assert_nil file
    refute File.exist?(File.join(dir, "dist"))
  end

  def test_optional_pre_generated_notice_validation_and_archive_collision
    dir = fixture
    input = File.join(dir, "manual.md")
    header = "# Third-party notices for fixture\n\n"
    ["", "# Third-party notices for wrong-package\n\nbody\n", header + "## License: UNKNOWN\nbody\n",
     header + "## License: MPL-2.0\n\n- mpl 0.2.0\n"].each do |content|
      File.write(input, content)
      status, log, file = generate(dir, "NOTICE_MODE" => "optional", "NOTICE_FILE" => "manual.md")
      assert status.success?, log
      assert_includes log, "::warning::"
      assert_nil file
    end
    content = header + "## License: MPL-2.0\n\n- mpl 0.2.0 — [MPL Source Code Form](<https://example.test/mpl/v0.2.0>)\n\nLicense text\n"
    File.write(input, content)
    status, log, notice = generate(dir, "NOTICE_MODE" => "optional", "NOTICE_FILE" => "manual.md")
    assert status.success?, log
    assert_equal content.b, File.binread(notice)
    File.write(File.join(dir, "third_party_notices.md"), "collision\n")
    status, log, archive = package(dir, notice: notice, extra: "third_party_notices.md")
    refute status.success?, log
    assert_includes log, "collides"
    refute File.exist?(archive)
  end

  def test_committed_release_smoke_fixture_generates_real_license_texts
    texts = [File.join(@dir, "smoke-a"), File.join(@dir, "smoke-b")].map do |dir|
      FileUtils.cp_r(File.join(ROOT, "tests/fixtures/release-smoke"), dir)
      status, log, file = generate(dir, "BINARY" => "release-smoke")
      assert status.success?, log
      File.read(file, encoding: "UTF-8")
    end
    assert_equal texts[0], texts[1]
    text = texts[0]
    assert_includes text, "# Third-party notices for release-smoke"
    ["`smoke-dual 1.2.3` (declared: MIT OR Apache-2.0)", "`smoke-mpl 0.4.1` (declared: MPL-2.0)",
     "`smoke-mit 2.0.0` (declared: MIT)", "## License: Apache-2.0", "## License: MIT", "## License: MPL-2.0",
     "Version 2.0, January 2004", "Mozilla Public License Version 2.0", "Permission is hereby granted, free of charge",
     "Copyright (c) 2026 Release Smoke Fixture", "Release smoke NOTICE: attribution text for smoke-dual.",
     "[MPL Source Code Form](<https://example.test/smoke-mpl/v0.4.1>)", "3.2. Distribution of Executable Form"].each do |expected|
      assert_includes text, expected
    end
    refute_includes text, @dir
  end

  def test_required_accepts_a_custom_config_through_cargo_about
    dir = fixture
    File.write(File.join(dir, "about.toml"), "accepted = [\"MIT\", \"Apache-2.0\", \"ISC\"]\nignore-build-dependencies = true\nignore-dev-dependencies = true\n")
    status, log, file = generate(dir, "NOTICE_CONFIG" => "about.toml")
    assert status.success?, log
    assert_includes File.read(file, encoding: "UTF-8"), "## License: MIT"
  end
end
