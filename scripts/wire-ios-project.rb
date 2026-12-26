#!/usr/bin/env ruby
# frozen_string_literal: true

# Wire DuskKit and the Rust library into the Capacitor Xcode project.
#
# `cap add ios` generates a project that knows only about the web shell, and
# `cap sync` rewrites `CapApp-SPM/Package.swift` on every run — so neither is
# the place for this. Done here, with the same library CocoaPods uses, because
# hand-editing `project.pbxproj` is how a project file gets quietly corrupted.
#
# Idempotent: safe to re-run after `cap sync` or `cap add ios`.
#
# Why DuskKit's *sources* rather than the package:
#
#   The package links the macOS static library for its own tests, and a local
#   package dependency would drag Xcode into resolving that. The sources
#   compile straight into the app target instead, and `import CDuskFFI`
#   resolves to the XCFramework's module — which is why
#   `build-xcframework.sh` names it `CDuskFFI` and not `DuskFFI`. One name,
#   two providers, no conditional imports.

require 'fileutils'
require 'xcodeproj'

ROOT = File.expand_path('..', __dir__)
PROJECT = File.join(ROOT, 'ios/App/App.xcodeproj')
XCFRAMEWORK = 'ffi/build/DuskFFI.xcframework'

project = Xcodeproj::Project.open(PROJECT)
target = project.targets.find { |t| t.name == 'App' } or abort 'no App target'

def group_for(project, path)
  project.main_group.find_subpath(path, true).tap { |g| g.set_source_tree('SOURCE_ROOT') }
end

# ---- DuskKit's Swift, compiled into the app target.
sources = Dir[File.join(ROOT, 'ios/DuskKit/Sources/DuskKit/*.swift')].sort
group = group_for(project, 'DuskKit')
added = []
sources.each do |abs|
  rel = Pathname.new(abs).relative_path_from(Pathname.new(File.join(ROOT, 'ios/App'))).to_s
  next if target.source_build_phase.files_references.any? { |r| r&.path == rel }

  ref = group.new_reference(rel)
  target.source_build_phase.add_file_reference(ref)
  added << File.basename(abs)
end

# ---- The Rust library. A static library inside an XCFramework is linked, not
# embedded: there is no dynamic library to copy into the bundle, and marking
# it "embed" makes Xcode fail the build looking for one.
framework_rel = Pathname.new(File.join(ROOT, 'src-tauri', XCFRAMEWORK))
                .relative_path_from(Pathname.new(File.join(ROOT, 'ios/App'))).to_s
unless target.frameworks_build_phase.files_references.any? { |r| r&.path == framework_rel }
  ref = group_for(project, 'Frameworks').new_reference(framework_rel)
  ref.explicit_file_type = 'wrapper.xcframework'
  target.frameworks_build_phase.add_file_reference(ref)
  added << 'DuskFFI.xcframework'
end

# ---- The plugin and the view controller that registers it, neither of
# which `cap add ios` knows about.
#
# Added inside the existing `App` group, whose own path is already `App`, so
# the reference is the bare file name. Giving it `App/DuskPlugin.swift` here
# produces `App/App/DuskPlugin.swift` and a build that cannot find its input.
app_group = project.main_group.find_subpath('App', true)
stale = project.files.select { |f| f.path.to_s.end_with?('App/DuskPlugin.swift') }
stale.each do |f|
  target.source_build_phase.remove_file_reference(f)
  f.remove_from_project
end
# Every Swift file in the app's own directory, so adding one is a matter of
# writing it rather than of remembering to come back here.
app_sources = Dir[File.join(ROOT, 'ios/App/App/*.swift')].map { |f| File.basename(f) }.sort
app_sources.each do |name|
  next if target.source_build_phase.files_references.any? { |r| r&.path == name }

  ref = app_group.new_reference(name)
  target.source_build_phase.add_file_reference(ref)
  added << name
end

# ---- Settings the above needs.
target.build_configurations.each do |config|
  s = config.build_settings
  # Swift 5, as Capacitor's template and Duel Binder both use. Not a
  # downgrade of DuskKit: its own package is tools-version 6 and `swift test`
  # checks it under Swift 6's strict concurrency, which is the stricter of
  # the two — code that passes there passes here. Forcing 6 on the app target
  # fails on handing a `CAPPluginCall`, which is not `Sendable`, to a `Task`.
  s['SWIFT_VERSION'] = '5.0'
  s['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
  s['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.darkharasho.dusk'
  # Found by the XCFramework, so no header search path is needed — but the
  # module map arrives through it and Swift needs modules enabled to see one.
  s['CLANG_ENABLE_MODULES'] = 'YES'
end

# ---- The UI test bundle, which is how the pull is actually checked.
#
# A refresh control draws its arc from the scroll view's *tracking* state, so
# nothing short of a finger — or a UI test, which is the same thing to UIKit
# — shows whether a pull works. Its own target, so none of it is linked into
# the app; and a shared scheme, so `xcodebuild test -scheme App` finds it
# rather than depending on what Xcode happened to generate for whoever ran
# it last.
UI_TESTS = 'AppUITests'
ui = project.targets.find { |t| t.name == UI_TESTS }
unless ui
  ui = project.new_target(:ui_test_bundle, UI_TESTS, :ios, '17.0')
  ui.add_dependency(target)
  added << "#{UI_TESTS} target"
end

ui_group = project.main_group.find_subpath(UI_TESTS, true).tap { |g| g.set_source_tree('SOURCE_ROOT') }
Dir[File.join(ROOT, "ios/App/#{UI_TESTS}/*.swift")].sort.each do |abs|
  rel = "#{UI_TESTS}/#{File.basename(abs)}"
  next if ui.source_build_phase.files_references.any? { |r| r&.path == rel }

  ui.source_build_phase.add_file_reference(ui_group.new_reference(rel))
  added << File.basename(abs)
end

ui.build_configurations.each do |config|
  s = config.build_settings
  s['SWIFT_VERSION'] = '5.0'
  s['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
  s['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.darkharasho.dusk.uitests'
  # Named explicitly: without it the bundle is called nothing at all, and
  # the build fails on two commands producing `-Runner.app/PlugIns/.xctest`.
  s['PRODUCT_NAME'] = '$(TARGET_NAME)'
  s['TEST_TARGET_NAME'] = 'App'
  s['GENERATE_INFOPLIST_FILE'] = 'YES'
  s['CODE_SIGNING_ALLOWED'] = 'YES'
  s['CODE_SIGN_IDENTITY'] = '-'
end

# ---- A shared scheme: build the app, test with the bundle above.
scheme_dir = File.join(PROJECT, 'xcshareddata', 'xcschemes')
scheme_path = File.join(scheme_dir, 'App.xcscheme')
unless File.exist?(scheme_path)
  scheme = Xcodeproj::XCScheme.new
  scheme.add_build_target(target)
  scheme.add_test_target(ui)
  scheme.set_launch_target(target)
  FileUtils.mkdir_p(scheme_dir)
  scheme.save_as(PROJECT, 'App', true)
  added << 'App scheme'
end

project.save
puts added.empty? ? 'already wired' : "wired: #{added.join(', ')}"
