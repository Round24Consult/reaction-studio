#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint screen_mirror.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'screen_mirror'
  s.version          = '0.0.1'
  s.summary          = 'Shows and records a Mac screen sent by rv24-mirror.'
  s.description      = <<-DESC
Receives the Mac screen from the rv24-mirror helper over USB or Wi-Fi, shows it live and records it.
                       DESC
  s.homepage         = 'https://github.com/Round24Consult/reaction-studio'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Round24Consult' => 'https://github.com/Round24Consult' }
  s.source           = { :path => '.' }
  s.source_files = 'screen_mirror/Sources/screen_mirror/**/*'
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.0'

  # If your plugin requires a privacy manifest, for example if it uses any
  # required reason APIs, update the PrivacyInfo.xcprivacy file to describe your
  # plugin's privacy impact, and then uncomment this line. For more information,
  # see https://developer.apple.com/documentation/bundleresources/privacy_manifest_files
  # s.resource_bundles = {'screen_mirror_privacy' => ['screen_mirror/Sources/screen_mirror/PrivacyInfo.xcprivacy']}
end
