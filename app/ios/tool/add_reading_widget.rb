# 홈 화면 책장 위젯 확장(ReadingWidgetExtension, iOS 17+: 기본형 · 벽 없이 · 투명형)을 Runner 프로젝트에 붙인다. 여러 번 돌려도 같다(이미 있으면 그대로).
# 앱 그룹(group.app.covebook) 권한을 Runner에도 넣는다(위젯과 앱이 rw.data · 표지를 주고받는 곳).
# 서명: 위젯 번들 app.covebook.ReadingWidget과 앱 그룹이 든 App Store 프로비저닝이 있어야 TestFlight 빌드가 된다.
# 그 전에는 CI(ios-widget-check)가 복사본 프로젝트에서 시뮬레이터로 컴파일만 확인한다.
# 쓰는 법: ruby tool/add_reading_widget.rb [프로젝트 경로(기본 ios/Runner.xcodeproj)]
require 'xcodeproj'

ios = File.expand_path('..', __dir__)
path = ARGV[0] || File.join(ios, 'Runner.xcodeproj')
project = Xcodeproj::Project.open(path)
name = 'ReadingWidgetExtension'
group_id = 'group.app.covebook'

app = project.targets.find { |t| t.name == 'Runner' } or abort('Runner 타깃이 없어요')

# 앱 그룹 권한(Runner)
ent = File.join(ios, 'Runner', 'Runner.entitlements')
plist = Xcodeproj::Plist.read_from_path(ent)
groups = plist['com.apple.security.application-groups'] ||= []
unless groups.include?(group_id)
  groups << group_id
  Xcodeproj::Plist.write_to_path(plist, ent)
end

if project.targets.any? { |t| t.name == name }
  project.save
  puts "#{name}: 이미 있어요"
  exit 0
end

target = project.new_target(:app_extension, name, :ios, '17.0', nil, :swift)
# new_target이 붙이는 Foundation.framework(옛 SDK 경로로 적힌다)는 뺀다: Swift가 알아서 잇는다
target.frameworks_build_phase.files.to_a.each do |bf|
  ref = bf.file_ref
  bf.remove_from_project
  ref&.remove_from_project
end
fw = project.main_group.children.find { |g| g.display_name == 'Frameworks' }
if fw
  fw.children.to_a.each { |g| g.remove_from_project if g.respond_to?(:children) && g.children.empty? }
  fw.remove_from_project if fw.children.empty?
end
group = project.main_group.find_subpath('ReadingWidget', true)
group.set_source_tree('<group>')
group.set_path('ReadingWidget')
swift = ['ReadingWidget.swift', 'ShelfWidget.swift'].map { |f| group.new_reference(f) }
group.new_reference('Info.plist')
group.new_reference('ReadingWidget.entitlements')
target.add_file_references(swift)
# 갈피 문장 명조: 앱의 글꼴 파일을 그대로 가리킨다(저장소에 두 벌 두지 않는다). Info.plist의 UIAppFonts와 이름이 같아야 한다
target.resources_build_phase.add_file_reference(group.new_reference('../../assets/fonts/NotoSerifKR-Regular.otf'))
# 위젯을 고르는 화면의 그림: 안드로이드와 같은 파일을 가리킨다
%w[frame niche cut].each do |k|
  target.resources_build_phase.add_file_reference(group.new_reference("../../android/app/src/main/res/drawable-nodpi/shelf_widget_#{k}_preview.webp"))
end

team = app.build_configurations.map { |c| c.build_settings['DEVELOPMENT_TEAM'] }.compact.first
target.build_configurations.each do |c|
  s = c.build_settings
  s['PRODUCT_BUNDLE_IDENTIFIER'] = 'app.covebook.ReadingWidget'
  s['PRODUCT_NAME'] = '$(TARGET_NAME)'
  s['INFOPLIST_FILE'] = 'ReadingWidget/Info.plist'
  s['GENERATE_INFOPLIST_FILE'] = 'NO'
  s['CODE_SIGN_ENTITLEMENTS'] = 'ReadingWidget/ReadingWidget.entitlements'
  s['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
  s['SWIFT_VERSION'] = '5.0'
  s['TARGETED_DEVICE_FAMILY'] = '1,2'
  s['SKIP_INSTALL'] = 'YES'
  s['APPLICATION_EXTENSION_API_ONLY'] = 'YES'
  s['LD_RUNPATH_SEARCH_PATHS'] = ['$(inherited)', '@executable_path/Frameworks', '@executable_path/../../Frameworks']
  s['DEVELOPMENT_TEAM'] = team if team
  # 앱과 같은 Flutter 설정(Generated.xcconfig의 FLUTTER_BUILD_NAME · NUMBER): 확장 버전이 앱과 같아야 App Store가 받는다
  base = app.build_configurations.find { |a| a.name == c.name }&.base_configuration_reference
  c.base_configuration_reference = base if base
end

# Runner에 넣기(PlugIns). Flutter의 Thin Binary 스크립트보다 앞에 둬야 빌드 순환 경고가 나지 않는다
embed = app.copy_files_build_phases.find { |p| p.name == 'Embed Foundation Extensions' } || app.new_copy_files_build_phase('Embed Foundation Extensions')
embed.dst_subfolder_spec = '13'
embed.dst_path = ''
file = embed.add_file_reference(target.product_reference, true)
file.settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }
thin = app.build_phases.index { |p| p.respond_to?(:name) && p.name.to_s.include?('Thin Binary') }
if thin
  app.build_phases.delete(embed)
  app.build_phases.insert(thin, embed)
end
app.add_dependency(target)

project.save
puts "#{name}: 붙였어요"
