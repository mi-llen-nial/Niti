#!/usr/bin/env python3
"""Generate the checked-in Xcode project using only Python's standard library."""
from pathlib import Path
import hashlib, json, plistlib, re

root = Path(__file__).resolve().parent
app = root / 'Niti'
project = root / 'Niti.xcodeproj'
project.mkdir(exist_ok=True)

def uid(label): return hashlib.sha256(label.encode()).hexdigest()[:24].upper()
def q(s): return '"' + str(s).replace('\\','\\\\').replace('"','\\"') + '"'
objects = {}
def obj(label, isa, attrs):
    key=uid(label); objects[key] = '{isa = '+isa+'; '+attrs+' };'; return key
def array(items): return '('+', '.join(items)+(',' if items else '')+')'

files = sorted(app.rglob('*.swift'))
source_builds=[]; refs=[]
for file in files:
    path = str(file.relative_to(root))
    ref = obj(path,'PBXFileReference',f'lastKnownFileType = sourcecode.swift; path = {q(path)}; sourceTree = SOURCE_ROOT;')
    refs.append(ref); source_builds.append(obj('build:'+path,'PBXBuildFile',f'fileRef = {ref};'))
resources=[]
for path,kind in [('Niti/Resources/Assets.xcassets','folder.assetcatalog'),('Niti/Resources/Localizable.xcstrings','text.json.xcstrings'),('Niti/Resources/PrivacyInfo.xcprivacy','text.xml'),('Niti/Resources/LaunchScreen.storyboard','file.storyboard')]:
    ref=obj(path,'PBXFileReference',f'lastKnownFileType = {kind}; path = {q(path)}; sourceTree = SOURCE_ROOT;')
    refs.append(ref); resources.append(obj('build:'+path,'PBXBuildFile',f'fileRef = {ref};'))
product = obj('app-product','PBXFileReference','explicitFileType = wrapper.application; path = Niti.app; sourceTree = BUILT_PRODUCTS_DIR;')
test_product = obj('test-product','PBXFileReference','explicitFileType = wrapper.cfbundle; path = NitiTests.xctest; sourceTree = BUILT_PRODUCTS_DIR;')
ui_product = obj('ui-product','PBXFileReference','explicitFileType = wrapper.cfbundle; path = NitiUITests.xctest; sourceTree = BUILT_PRODUCTS_DIR;')
products = obj('products','PBXGroup',f'children = {array([product,test_product,ui_product])}; name = Products; sourceTree = "<group>";')
test_builds=[]; ui_builds=[]
for folder,target in [('NitiTests',test_builds),('NitiUITests',ui_builds)]:
    for file in sorted((root/folder).glob('*.swift')):
        path=str(file.relative_to(root)); ref=obj(path,'PBXFileReference',f'lastKnownFileType = sourcecode.swift; path = {q(path)}; sourceTree = SOURCE_ROOT;'); refs.append(ref); target.append(obj('build:'+path,'PBXBuildFile',f'fileRef = {ref};'))
groups = obj('main-group','PBXGroup',f'children = {array(refs+[products])}; sourceTree = "<group>";')

def config_list(target):
    configs=[]
    for name in ['Debug','Staging','Release']:
        if target == 'project':
            settings='CLANG_ENABLE_MODULES = YES; IPHONEOS_DEPLOYMENT_TARGET = 17.0; SDKROOT = iphoneos; SWIFT_VERSION = 6.0; SWIFT_STRICT_CONCURRENCY = complete; SWIFT_EMIT_LOC_STRINGS = YES; ENABLE_USER_SCRIPT_SANDBOXING = YES;'
            settings += ' DEBUG_INFORMATION_FORMAT = dwarf; SWIFT_OPTIMIZATION_LEVEL = "-Onone"; ENABLE_TESTABILITY = YES;' if name == 'Debug' else ' DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym"; SWIFT_COMPILATION_MODE = wholemodule; SWIFT_OPTIMIZATION_LEVEL = "-O";'
            settings += ' SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;' if name == 'Debug' else ''
            extra=''
        elif target == 'app':
            path=f'Niti/Configuration/{name}.xcconfig'; configref=obj(path,'PBXFileReference',f'lastKnownFileType = text.xcconfig; path = {q(path)}; sourceTree = SOURCE_ROOT;')
            settings='PRODUCT_NAME = Niti; PRODUCT_BUNDLE_IDENTIFIER = "$(NITI_BUNDLE_ID)"; INFOPLIST_FILE = "Niti/Configuration/'+name+'-Info.plist"; ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon; ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor; CODE_SIGN_STYLE = Automatic; CODE_SIGN_ENTITLEMENTS = "$(NITI_ENTITLEMENTS)"; DEVELOPMENT_TEAM = "$(NITI_TEAM_ID)"; TARGETED_DEVICE_FAMILY = 1; MARKETING_VERSION = "$(NITI_MARKETING_VERSION)"; CURRENT_PROJECT_VERSION = "$(NITI_BUILD_NUMBER)"; GENERATE_INFOPLIST_FILE = NO; LD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/Frameworks";'
            extra=f'baseConfigurationReference = {configref};'
        else:
            settings=f'PRODUCT_NAME = "$(TARGET_NAME)"; PRODUCT_BUNDLE_IDENTIFIER = app.findudu.{target}; GENERATE_INFOPLIST_FILE = YES; TARGETED_DEVICE_FAMILY = 1; CODE_SIGN_STYLE = Automatic;'
            if target=='tests': settings += ' TEST_HOST = "$(BUILT_PRODUCTS_DIR)/Niti.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/Niti"; BUNDLE_LOADER = "$(TEST_HOST)";'
            else: settings += ' TEST_TARGET_NAME = Niti;'
            extra=''
        configs.append(obj(f'{target}-config-{name}','XCBuildConfiguration',f'{extra} buildSettings = {{ {settings} }}; name = {name};'))
    return obj(target+'-config-list','XCConfigurationList',f'buildConfigurations = {array(configs)}; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')

target_id=uid('app-target')
def phase(name,isa,files): return obj(name,isa,f'buildActionMask = 2147483647; files = {array(files)}; runOnlyForDeploymentPostprocessing = 0;')
guard_script='PYTHONDONTWRITEBYTECODE=1 /usr/bin/python3 "$SRCROOT/../scripts/ios_release_guard.py"'
guard_phase=obj('release-validation','PBXShellScriptBuildPhase',f'buildActionMask = 2147483647; files = (); inputPaths = ("$(SRCROOT)/../scripts/ios_release_guard.py"); outputPaths = (); name = "Validate Release Configuration"; runOnlyForDeploymentPostprocessing = 0; alwaysOutOfDate = 1; shellPath = /bin/sh; shellScript = {q(guard_script)};')
app_phases=[guard_phase,phase('app-sources','PBXSourcesBuildPhase',source_builds),phase('app-frameworks','PBXFrameworksBuildPhase',[]),phase('app-resources','PBXResourcesBuildPhase',resources)]
app_target=obj('app-target','PBXNativeTarget',f'buildConfigurationList = {config_list("app")}; buildPhases = {array(app_phases)}; buildRules = (); dependencies = (); name = Niti; productName = Niti; productReference = {product}; productType = "com.apple.product-type.application";')
targets=[app_target]
for target,name,builds,prod in [('tests','NitiTests',test_builds,test_product),('uitests','NitiUITests',ui_builds,ui_product)]:
    proxy=obj(target+'-proxy','PBXContainerItemProxy',f'containerPortal = {uid("project")}; proxyType = 1; remoteGlobalIDString = {app_target}; remoteInfo = Niti;')
    dep=obj(target+'-dependency','PBXTargetDependency',f'target = {app_target}; targetProxy = {proxy};')
    phases=[phase(target+'-sources','PBXSourcesBuildPhase',builds),phase(target+'-frameworks','PBXFrameworksBuildPhase',[]),phase(target+'-resources','PBXResourcesBuildPhase',[])]
    targets.append(obj(target+'-target','PBXNativeTarget',f'buildConfigurationList = {config_list(target)}; buildPhases = {array(phases)}; buildRules = (); dependencies = {array([dep])}; name = {name}; productName = {name}; productReference = {prod}; productType = "com.apple.product-type.bundle.{"ui-testing" if target=="uitests" else "unit-test"}";'))
project_id=obj('project','PBXProject',f'attributes = {{ LastUpgradeCheck = 2700; BuildIndependentTargetsInParallel = YES; }}; buildConfigurationList = {config_list("project")}; compatibilityVersion = "Xcode 14.0"; developmentRegion = ru; hasScannedForEncodings = 0; knownRegions = (ru,en,Base); mainGroup = {groups}; productRefGroup = {products}; projectDirPath = ""; projectRoot = ""; targets = {array(targets)};')
(project/'project.pbxproj').write_text('// !$*UTF8*$!\n{ archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n'+'\n'.join(f'{key} = {value}' for key,value in objects.items())+f'\n}}; rootObject = {project_id}; }}\n')

def ref(target,name): return f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid(target)}" BuildableName="{name}" BlueprintName="{name.split(".")[0]}" ReferencedContainer="container:Niti.xcodeproj"/>'
scheme=f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2700" version="1.7">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{ref('app-target','Niti.app')}</BuildActionEntry></BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables><TestableReference skipped="NO">{ref('tests-target','NitiTests.xctest')}</TestableReference><TestableReference skipped="NO">{ref('uitests-target','NitiUITests.xctest')}</TestableReference></Testables></TestAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">{ref('app-target','Niti.app')}</BuildableProductRunnable></LaunchAction>
<ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">{ref('app-target','Niti.app')}</BuildableProductRunnable></ProfileAction><AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/></Scheme>'''
scheme_dir=project/'xcshareddata/xcschemes'; scheme_dir.mkdir(parents=True,exist_ok=True); (scheme_dir/'Niti.xcscheme').write_text(scheme)

for configuration in ['Debug','Staging','Release']:
    # Release.xcconfig is maintained independently so Archive and the CLI use the same settings.
    if configuration != 'Release':
        base='http:/$()/127.0.0.1:8000' if configuration=='Debug' else 'https:/$()/api.example.invalid'
        apns_environment='development' if configuration=='Debug' else 'production'
        build_number=14 if configuration=='Debug' else 6
        config=f'NITI_ENTITLEMENTS = Niti/Configuration/Push.entitlements\nNITI_ENTITLEMENTS[sdk=iphonesimulator*] = Niti/Configuration/Local.entitlements\nNITI_ASSOCIATED_DOMAIN =\nAPNS_ENABLED = YES\nAPNS_ENABLED[sdk=iphonesimulator*] = NO\nAPNS_ENVIRONMENT = {apns_environment}\nNITI_BUNDLE_ID = app.findudu.ios\nNITI_TEAM_ID =\nNITI_MARKETING_VERSION = 1.0.0\nNITI_BUILD_NUMBER = {build_number}\nAPI_BASE_URL = {base}\nPUBLIC_WEB_URL = {base}\nAPI_REQUEST_TIMEOUT = 25\n#include? "Local.xcconfig"\n'
        if configuration=='Debug': config+='#include? "DebugDevice.local.xcconfig"\n'
        (app/'Configuration'/f'{configuration}.xcconfig').write_text(config)
    info={'CFBundleDevelopmentRegion':'ru','CFBundleDisplayName':'Niti','CFBundleExecutable':'$(EXECUTABLE_NAME)','CFBundleIdentifier':'$(PRODUCT_BUNDLE_IDENTIFIER)','CFBundleInfoDictionaryVersion':'6.0','CFBundleName':'$(PRODUCT_NAME)','CFBundlePackageType':'APPL','CFBundleShortVersionString':'$(MARKETING_VERSION)','CFBundleVersion':'$(CURRENT_PROJECT_VERSION)','LSRequiresIPhoneOS':True,'UILaunchStoryboardName':'LaunchScreen','UIApplicationSceneManifest':{'UIApplicationSupportsMultipleScenes':False},'UISupportedInterfaceOrientations':['UIInterfaceOrientationPortrait','UIInterfaceOrientationLandscapeLeft','UIInterfaceOrientationLandscapeRight'],'NSLocationWhenInUseUsageDescription':'Геопозиция нужна для карты и напоминаний о пропажах рядом. Напоминания можно включить в настройках Niti.','APNS_ENABLED':'$(APNS_ENABLED)','APNS_ENVIRONMENT':'$(APNS_ENVIRONMENT)','API_BASE_URL':'$(API_BASE_URL)','PUBLIC_WEB_URL':'$(PUBLIC_WEB_URL)','CFBundleURLTypes':[{'CFBundleURLName':'findudu','CFBundleURLSchemes':['findudu','niti']} ]}
    info['ITSAppUsesNonExemptEncryption']=False
    info['API_REQUEST_TIMEOUT']='$(API_REQUEST_TIMEOUT)'
    if configuration=='Debug': info['NSAppTransportSecurity']={'NSAllowsLocalNetworking':True,'NSExceptionDomains':{'localhost':{'NSExceptionAllowsInsecureHTTPLoads':True},'127.0.0.1':{'NSExceptionAllowsInsecureHTTPLoads':True}}}; info['NSLocalNetworkUsageDescription']='Подключение к локальному серверу Niti для разработки.'
    (app/'Configuration'/f'{configuration}-Info.plist').write_bytes(plistlib.dumps(info))
strings={}
for file in files:
    for value in re.findall(r'"([^"\n]*[А-Яа-я][^"\n]*)"',file.read_text()):
        if '\\(' not in value and '<' not in value and '://' not in value:
            value=value.replace('\\n','\n')
            strings[value]={'localizations':{'ru':{'stringUnit':{'state':'translated','value':value}}}}
for key, forms in {'%lld баллов': ['%lld балл','%lld балла','%lld баллов','%lld балла'], '%lld оценок': ['%lld оценка','%lld оценки','%lld оценок','%lld оценки']}.items():
    strings[key]={'localizations':{'ru':{'variations':{'plural':{quantity:{'stringUnit':{'state':'translated','value':value}} for quantity,value in zip(['one','few','many','other'],forms)}}}}}
(app/'Resources/Localizable.xcstrings').write_text(json.dumps({'sourceLanguage':'ru','strings':strings,'version':'1.0'},ensure_ascii=False,indent=2)+'\n')
print('Generated Niti.xcodeproj with',len(files),'Swift sources and',len(strings),'localized strings')
