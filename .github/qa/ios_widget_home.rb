# 가상 아이폰 홈 화면에 '읽는 책' 위젯을 올려 눌러 보는 점검(ios-widget-check의 home)용 UI 시험 프로젝트를 만든다.
# 앱 프로젝트는 건드리지 않는다. 쓰는 법: ruby ios_widget_home.rb <만들 폴더>
require 'fileutils'
require 'xcodeproj'

dir = File.expand_path(ARGV[0] || abort('폴더를 주세요'))
FileUtils.mkdir_p(dir)
FileUtils.cp(File.join(__dir__, 'ios_widget_home.swift'), File.join(dir, 'WidgetHome.swift'))
project = Xcodeproj::Project.new(File.join(dir, 'WidgetHome.xcodeproj'))
target = project.new_target(:ui_test_bundle, 'WidgetHome', :ios, '17.0', nil, :swift)
target.frameworks_build_phase.files.to_a.each(&:remove_from_project)
target.add_file_references([project.main_group.new_reference('WidgetHome.swift')])
target.build_configurations.each do |c|
  c.build_settings.merge!(
    'PRODUCT_BUNDLE_IDENTIFIER' => 'app.covebook.qa.widgethome', 'PRODUCT_NAME' => '$(TARGET_NAME)',
    'GENERATE_INFOPLIST_FILE' => 'YES', 'SWIFT_VERSION' => '5.0', 'IPHONEOS_DEPLOYMENT_TARGET' => '17.0',
    'CODE_SIGN_STYLE' => 'Manual', 'CODE_SIGN_IDENTITY' => '-', 'TARGETED_DEVICE_FAMILY' => '1')
end
project.save
scheme = Xcodeproj::XCScheme.new
scheme.add_test_target(target)
scheme.save_as(project.path, 'WidgetHome')
puts project.path
