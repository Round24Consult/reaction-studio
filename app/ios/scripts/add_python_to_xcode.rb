# Adds the on-device download engine (embedded Python + yt-dlp) to the Runner target.
# Idempotent. Run with CocoaPods' Ruby, which ships the xcodeproj gem:
#   GEM_HOME=$(brew --prefix cocoapods)/libexec $(brew --prefix ruby)/bin/ruby app/ios/scripts/add_python_to_xcode.rb
require "xcodeproj"

project = Xcodeproj::Project.open(File.expand_path("../Runner.xcodeproj", __dir__))
target = project.targets.find { |t| t.name == "Runner" }
runner = project.main_group.children.find { |g| g.display_name == "Runner" }

# Native sources: the C bridge to CPython and the Swift engine.
%w[RSPython.h RSPython.c DeviceEngine.swift].each do |name|
  next if runner.files.any? { |f| f.path == name }
  ref = runner.new_reference(name)
  target.source_build_phase.add_file_reference(ref) unless name.end_with?(".h")
end

# Python.xcframework (fetched by scripts/setup_python.sh): link it, and embed and sign it.
frameworks = project.main_group.children.find { |g| g.display_name == "Frameworks" } ||
             project.main_group.new_group("Frameworks")
python = project.files.find { |f| f.path == "Python.xcframework" } ||
         frameworks.new_reference("Python.xcframework")
unless target.frameworks_build_phase.files_references.include?(python)
  target.frameworks_build_phase.add_file_reference(python)
end
embed = target.copy_files_build_phases.find { |p| p.name == "Embed Frameworks" }
unless embed.files_references.include?(python)
  build_file = embed.add_file_reference(python)
  build_file.settings = { "ATTRIBUTES" => %w[CodeSignOnCopy RemoveHeadersOnCopy] }
end

# The engine's own Python code, copied into the bundle as "app".
python_group = project.main_group.children.find { |g| g.display_name == "python" } ||
               project.main_group.new_group("python", "python")
app_folder = python_group.children.find { |c| c.path == "app" } || python_group.new_reference("app")
app_folder.last_known_file_type = "folder"
unless target.resources_build_phase.files_references.include?(app_folder)
  target.resources_build_phase.add_file_reference(app_folder)
end

# Install the standard library and turn binary modules into signed frameworks
# (after resources are copied, before frameworks are embedded).
name = "Process Python libraries"
phase = target.shell_script_build_phases.find { |p| p.name == name } ||
        target.new_shell_script_build_phase(name)
phase.shell_script = <<~SH
  set -e
  if [ ! -d "$PROJECT_DIR/Python.xcframework" ] || [ ! -d "$PROJECT_DIR/python/app_packages" ]; then
    echo "error: Python for iOS is missing. Run app/ios/scripts/setup_python.sh first."
    exit 1
  fi
  # Simulator builds may run without a signing identity; sign the modules ad hoc then.
  if [ -z "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then export EXPANDED_CODE_SIGN_IDENTITY="-"; fi
  source "$PROJECT_DIR/Python.xcframework/build/utils.sh"
  rsync -au --delete --exclude .requirements "$PROJECT_DIR/python/app_packages/" "$CODESIGNING_FOLDER_PATH/app_packages/"
  install_python Python.xcframework app app_packages
SH
phase.always_out_of_date = "1"
phase.show_env_vars_in_log = "0"
target.build_phases.delete(phase)
target.build_phases.insert(target.build_phases.index(target.resources_build_phase) + 1, phase)

# Build settings from the CPython iOS guide.
target.build_configurations.each do |config|
  settings = config.build_settings
  settings["FRAMEWORK_SEARCH_PATHS"] = (Array(settings["FRAMEWORK_SEARCH_PATHS"] || "$(inherited)") +
                                        ["$(PROJECT_DIR)"]).uniq
  settings["HEADER_SEARCH_PATHS"] = (Array(settings["HEADER_SEARCH_PATHS"] || "$(inherited)") +
                                     ['"$(BUILT_PRODUCTS_DIR)/Python.framework/Headers"']).uniq
  settings["ENABLE_USER_SCRIPT_SANDBOXING"] = "NO"
  settings["CLANG_WARN_QUOTED_INCLUDE_IN_FRAMEWORK_HEADER"] = "NO"
  # BeeWare's utils.sh installs the binary modules for one architecture (lib-$ARCHS), so the
  # simulator build is arm64 only (Apple silicon Macs). Device builds are arm64 anyway.
  settings["EXCLUDED_ARCHS[sdk=iphonesimulator*]"] = "x86_64"
end

project.save
puts "Runner target now embeds Python for the on-device download engine."
