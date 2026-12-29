Pod::Spec.new do |s|
  s.name = 'reaction_composer'
  s.version = '0.0.1'
  s.summary = 'Reaction Studio media composition engine'
  s.description = s.summary
  s.homepage = 'https://github.com/Round24Consult/reaction-studio'
  s.license = { :file => '../LICENSE' }
  s.author = { 'Round24' => 'support@round24.com' }
  s.source = { :path => '.' }
  s.source_files = 'Classes/**/*.swift'
  s.dependency 'FlutterMacOS'
  s.platform = :osx, '14.0'
  s.swift_version = '5.0'
end
