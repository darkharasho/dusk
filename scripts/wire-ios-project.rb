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

# Drop sources that are no longer on disk.
#
# Everything below only ever *adds*, which is right for a script that runs
# after `cap sync` — but it means a renamed or deleted Swift file leaves a
# reference behind, and Xcode fails the build on an input it cannot find
# rather than ignoring it. Only Swift is pruned, and only by whether the
# file exists: the C sources come from a submodule that is either checked
# out or aborted on above, and the XCFramework is a build product.
def prune_missing(target)
  gone = target.source_build_phase.files.select do |build_file|
    ref = build_file.file_ref
    # `real_path` resolves the reference through its group, which is the
    # only way to get this right: the app's own sources are referenced by
    # bare name inside a group whose path is already `App`.
    next false unless ref&.path.to_s.end_with?('.swift')

    !File.exist?(ref.real_path)
  end
  gone.each do |build_file|
    name = File.basename(build_file.file_ref.path.to_s)
    build_file.file_ref.remove_from_project
    build_file.remove_from_project
    yield name
  end
end

removed = []
prune_missing(target) { |name| removed << name }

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

# ---- The streaming client: the protocol, the vendored decoder, and Dusk's
# own glue. See ios/vendor/NOTICE.md for where each came from.
#
# Compiled into the app target rather than built as a library of its own, for
# the same reason DuskKit's sources are: a second target means a second set of
# build settings to keep in step, and the only thing this one would buy is a
# build phase boundary nothing needs.
COMMON = 'ios/vendor/moonlight-common-c'

# All of moonlight-common-c but `Pairing.c`: a pairing API Dusk does not use,
# because pairing happens in dusk-core with this device's Keychain identity.
# It is also the only file that includes <expat.h>, so leaving it out drops a
# whole library from the link.
#
# Nothing else is skipped, and three files that look skippable are not:
# ConnectionTester.c defines LiGetPortFlagsFromStage, which the callbacks use;
# FakeCallbacks.c defines fixupMissingCallbacks, which LiStartConnection
# calls; RecorderCallbacks.c is in the same web. Leaving them out linked
# cleanly right up to the final Ld and then did not.
COMMON_SKIP = %w[Pairing.c].freeze

stream_sources =
  Dir[File.join(ROOT, COMMON, 'src/*.c')].reject { |f| COMMON_SKIP.include?(File.basename(f)) } +
  Dir[File.join(ROOT, COMMON, 'enet/*.c')] +
  [File.join(ROOT, COMMON, 'nanors/rs.c'),
   File.join(ROOT, COMMON, 'nanors/deps/obl/oblas_common.c'),
   File.join(ROOT, COMMON, 'nanors/deps/obl/oblas_lite.c')] +
  Dir[File.join(ROOT, 'ios/vendor/moonlight-ios/*.m')] +
  Dir[File.join(ROOT, 'ios/Stream/*.m')]

unless File.exist?(File.join(ROOT, COMMON, 'src/Limelight.h'))
  abort "#{COMMON} is empty. Run scripts/fetch-ios-deps.sh."
end

stream_group = group_for(project, 'Stream')
stream_sources.sort.each do |abs|
  rel = Pathname.new(abs).relative_path_from(Pathname.new(File.join(ROOT, 'ios/App'))).to_s
  next if target.source_build_phase.files_references.any? { |r| r&.path == rel }

  ref = stream_group.new_reference(rel)
  target.source_build_phase.add_file_reference(ref)
  added << File.basename(abs)
end

# ---- libopus and libcrypto, which are not in the repository: see
# scripts/fetch-ios-deps.sh. Linked per SDK because each slice is a separate
# archive — the simulator's is fat (arm64 + x86_64) and the device's is not,
# so `lipo` cannot combine them and an xcframework would be two files to
# assemble for libraries nobody here built.
DEPS = 'ios/vendor/deps'
%w[opus/lib openssl/lib].each do |libdir|
  unless Dir.exist?(File.join(ROOT, DEPS, libdir))
    abort "#{DEPS}/#{libdir} is missing. Run scripts/fetch-ios-deps.sh."
  end
end

# ---- Settings the above needs.
target.build_configurations.each do |config|
  s = config.build_settings
  # The streaming client's headers. `opus/include/opus` rather than
  # `opus/include`, because Connection.m includes "opus_multistream.h"
  # unqualified, as upstream does.
  s['HEADER_SEARCH_PATHS'] = [
    '$(inherited)',
    "$(SRCROOT)/../../#{COMMON}/src",
    "$(SRCROOT)/../../#{COMMON}/enet/include",
    "$(SRCROOT)/../../#{COMMON}/nanors",
    "$(SRCROOT)/../../#{COMMON}/nanors/deps/obl",
    "$(SRCROOT)/../../#{DEPS}/opus/include/opus",
    "$(SRCROOT)/../../#{DEPS}/openssl/include",
    '$(SRCROOT)/../vendor/moonlight-ios',
    '$(SRCROOT)/../Stream'
  ]
  s['LIBRARY_SEARCH_PATHS[sdk=iphoneos*]'] = [
    '$(inherited)',
    "$(SRCROOT)/../../#{DEPS}/opus/lib/iOS",
    "$(SRCROOT)/../../#{DEPS}/openssl/lib/iOS"
  ]
  s['LIBRARY_SEARCH_PATHS[sdk=iphonesimulator*]'] = [
    '$(inherited)',
    "$(SRCROOT)/../../#{DEPS}/opus/lib/iOS-Sim",
    "$(SRCROOT)/../../#{DEPS}/openssl/lib/iOS-Sim"
  ]
  # libssl as well as libcrypto: PlatformCrypto.c's
  # `PltProbeServerTlsIdentity` speaks TLS to the host to read its
  # certificate, which is SSL_* rather than EVP_*.
  s['OTHER_LDFLAGS'] = ['$(inherited)', '-lopus', '-lssl', '-lcrypto']
  # `__APPLE_USE_RFC_3542` is what moonlight-common-c's own Xcode project
  # defines; without it <netinet/in.h> hides the IPV6_PKTINFO the library
  # needs. NDEBUG switches off its verbose per-packet logging.
  s['GCC_PREPROCESSOR_DEFINITIONS'] = ['$(inherited)', '__APPLE_USE_RFC_3542', 'NDEBUG=1']
  s['GCC_C_LANGUAGE_STANDARD'] = 'gnu11'
  # enet and nanors are third-party C compiled with the app's warning
  # settings. They are not Dusk's to fix and must not fail the build.
  s['GCC_WARN_64_TO_32_BIT_CONVERSION'] = 'NO'
  s['GCC_TREAT_WARNINGS_AS_ERRORS'] = 'NO'
  # The vendored Objective-C and the protocol, as Swift sees them.
  s['SWIFT_OBJC_BRIDGING_HEADER'] = '$(SRCROOT)/../Stream/Dusk-Bridging-Header.h'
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

prune_missing(ui) { |name| removed << name }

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

# ---- The unit test bundle, which is how the streaming client's own
# callbacks are checked.
#
# A *unit* bundle rather than another UI one, and the difference is the
# whole point: this one is loaded into the app, so it can call `ArInit` and
# `DuskAudioRenderer` directly and time them. The question it exists to
# answer — can opening the audio device hold up the input stream — cannot be
# asked from outside the process.
UNIT_TESTS = 'AppTests'
unit = project.targets.find { |t| t.name == UNIT_TESTS }
unless unit
  unit = project.new_target(:unit_test_bundle, UNIT_TESTS, :ios, '17.0')
  unit.add_dependency(target)
  added << "#{UNIT_TESTS} target"
end

unit_group = project.main_group.find_subpath(UNIT_TESTS, true).tap { |g| g.set_source_tree('SOURCE_ROOT') }
Dir[File.join(ROOT, "ios/App/#{UNIT_TESTS}/*.swift")].sort.each do |abs|
  rel = "#{UNIT_TESTS}/#{File.basename(abs)}"
  next if unit.source_build_phase.files_references.any? { |r| r&.path == rel }

  unit.source_build_phase.add_file_reference(unit_group.new_reference(rel))
  added << File.basename(abs)
end

prune_missing(unit) { |name| removed << name }

unit.build_configurations.each do |config|
  s = config.build_settings
  s['SWIFT_VERSION'] = '5.0'
  s['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
  s['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.darkharasho.dusk.tests'
  s['PRODUCT_NAME'] = '$(TARGET_NAME)'
  s['GENERATE_INFOPLIST_FILE'] = 'YES'
  s['CODE_SIGNING_ALLOWED'] = 'YES'
  s['CODE_SIGN_IDENTITY'] = '-'
  # Loaded into the app, which is what makes the C callable at all.
  s['TEST_HOST'] = '$(BUILT_PRODUCTS_DIR)/App.app/App'
  s['BUNDLE_LOADER'] = '$(TEST_HOST)'
  # The same view of the streaming client the app has. Headers as well as
  # the bridging header: `Limelight.h` is reached by name.
  s['SWIFT_OBJC_BRIDGING_HEADER'] = '$(SRCROOT)/../Stream/Dusk-Bridging-Header.h'
  s['HEADER_SEARCH_PATHS'] = [
    '$(inherited)',
    "$(SRCROOT)/../../#{COMMON}/src",
    '$(SRCROOT)/../vendor/moonlight-ios',
    '$(SRCROOT)/../Stream'
  ]
  s['CLANG_ENABLE_MODULES'] = 'YES'
end

# ---- A shared scheme: build the app, test with the bundle above.
scheme_dir = File.join(PROJECT, 'xcshareddata', 'xcschemes')
scheme_path = File.join(scheme_dir, 'App.xcscheme')
# Rewritten rather than only created: a scheme written before a test bundle
# existed does not list it, and `xcodebuild -only-testing:` then refuses the
# target with a message about test plans that says nothing about why.
scheme = File.exist?(scheme_path) ? Xcodeproj::XCScheme.new(scheme_path) : Xcodeproj::XCScheme.new
listed = scheme.test_action.testables.map { |t| t.buildable_references.first&.target_name }
[unit, ui].each do |bundle|
  next if listed.include?(bundle.name)

  scheme.add_test_target(bundle)
  added << "#{bundle.name} in the scheme"
end
unless File.exist?(scheme_path)
  scheme.add_build_target(target)
  scheme.set_launch_target(target)
  added << 'App scheme'
end
FileUtils.mkdir_p(scheme_dir)
scheme.save_as(PROJECT, 'App', true)

project.save
notes = []
notes << "wired: #{added.join(', ')}" unless added.empty?
notes << "dropped: #{removed.join(', ')}" unless removed.empty?
puts notes.empty? ? 'already wired' : notes.join('; ')
