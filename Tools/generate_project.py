"""Generate the standalone Xcode project; no external packages required."""
from pathlib import Path
import hashlib, json

root=Path(__file__).resolve().parents[1]
project=root/'BarPower.xcodeproj'
project.mkdir(exist_ok=True)
objects=[]
def uid(key): return hashlib.sha1(key.encode()).hexdigest()[:24].upper()
def q(x): return json.dumps(x,ensure_ascii=False)
def put(key,body): 
    i=uid(key);objects.append(f'\t\t{i} = {{ {body} }};'); return i
def arr(values): return '('+', '.join(values)+',)' if values else '()'
source_names=sorted([x.name for x in (root/'BarPower').glob('*.swift')])
builds=[]; apprefs=[]
for n in source_names:
    ref=put('ref:'+n,f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {q(n)}; sourceTree = "<group>";')
    apprefs.append(ref)
    builds.append(put('build:'+n,f'isa = PBXBuildFile; fileRef = {ref};'))
for n, ft in [('Segments.h','sourcecode.c.h'), ('Segments.c','sourcecode.c.c')]:
    ref=put('ref:'+n,f'isa = PBXFileReference; lastKnownFileType = {ft}; path = {q(n)}; sourceTree = "<group>";')
    apprefs.append(ref)
    if n.endswith('.c'):
        builds.append(put('build:'+n,f'isa = PBXBuildFile; fileRef = {ref};'))
core_ref=put('ref:MeterCore.swift','isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = MeterCore.swift; sourceTree = "<group>";')
builds.append(put('build:MeterCore.swift',f'isa = PBXBuildFile; fileRef = {core_ref};'))
asset_ref=put('ref:assets','isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = Assets.xcassets; sourceTree = "<group>";')
asset_build=put('build:assets',f'isa = PBXBuildFile; fileRef = {asset_ref};')
plist_ref=put('ref:plist','isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Info.plist; sourceTree = "<group>";')
apprefs += [asset_ref,plist_ref]
product=put('product','isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = BarPower.app; sourceTree = BUILT_PRODUCTS_DIR;')
app_group=put('appgroup',f'isa = PBXGroup; children = {arr(apprefs)}; path = BarPower; sourceTree = "<group>";')
core_group=put('coregroup',f'isa = PBXGroup; children = {arr([core_ref])}; path = Core; sourceTree = "<group>";')
products=put('products',f'isa = PBXGroup; children = {arr([product])}; name = Products; sourceTree = "<group>";')
main=put('main',f'isa = PBXGroup; children = {arr([app_group,core_group,products])}; sourceTree = "<group>";')
sources=put('sources',f'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = {arr(builds)}; runOnlyForDeploymentPostprocessing = 0;')
resources=put('resources',f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = {arr([asset_build])}; runOnlyForDeploymentPostprocessing = 0;')
frameworks=put('frameworks','isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
def cfg(key, name, d):
    settings=' '.join(f'{k} = {q(v) if isinstance(v,str) else v};' for k,v in d.items())
    return put(key,f'isa = XCBuildConfiguration; buildSettings = {{ {settings} }}; name = {name};')
project_base={'ALWAYS_SEARCH_USER_PATHS':'NO','CLANG_ENABLE_MODULES':'YES','CLANG_ENABLE_OBJC_ARC':'YES','IPHONEOS_DEPLOYMENT_TARGET':'17.0','SDKROOT':'iphoneos','SWIFT_VERSION':'5.0','ENABLE_USER_SCRIPT_SANDBOXING':'YES'}
target_base={'SWIFT_OBJC_BRIDGING_HEADER':'BarPower/Segments.h','ASSETCATALOG_COMPILER_APPICON_NAME':'AppIcon','ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME':'AccentColor','CODE_SIGN_STYLE':'Automatic','CURRENT_PROJECT_VERSION':'6','GENERATE_INFOPLIST_FILE':'NO','INFOPLIST_FILE':'BarPower/Info.plist','INFOPLIST_KEY_UIApplicationSceneManifest_Generation':'YES','IPHONEOS_DEPLOYMENT_TARGET':'17.0','LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks','MARKETING_VERSION':'1.1.2','PRODUCT_BUNDLE_IDENTIFIER':'com.nightoffice.barpower','PRODUCT_NAME':'BarPower','SUPPORTED_PLATFORMS':'iphoneos iphonesimulator','SUPPORTS_MACCATALYST':'NO','SWIFT_EMIT_LOC_STRINGS':'YES','SWIFT_VERSION':'5.0','TARGETED_DEVICE_FAMILY':'1,2'}
pc=[];tc=[]
for name in ['Debug','Release']:
    p=dict(project_base,DEBUG_INFORMATION_FORMAT='dwarf' if name=='Debug' else 'dwarf-with-dsym',SWIFT_OPTIMIZATION_LEVEL='-Onone' if name=='Debug' else '-O',ENABLE_TESTABILITY='YES' if name=='Debug' else 'NO')
    t=dict(target_base,SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG' if name=='Debug' else '')
    pc.append(cfg('proj'+name,name,p));tc.append(cfg('tgt'+name,name,t))
pcl=put('projectConfigList',f'isa = XCConfigurationList; buildConfigurations = {arr(pc)}; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
tcl=put('targetConfigList',f'isa = XCConfigurationList; buildConfigurations = {arr(tc)}; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
target=put('target',f'isa = PBXNativeTarget; buildConfigurationList = {tcl}; buildPhases = {arr([sources,frameworks,resources])}; buildRules = (); dependencies = (); name = BarPower; productName = BarPower; productReference = {product}; productType = "com.apple.product-type.application";')
root_id=put('project',f'isa = PBXProject; attributes = {{ BuildIndependentTargetsInParallel = YES; LastSwiftUpdateCheck = 1600; LastUpgradeCheck = 1600; TargetAttributes = {{ {target} = {{ CreatedOnToolsVersion = "16.0"; }}; }}; }}; buildConfigurationList = {pcl}; compatibilityVersion = "Xcode 14.0"; developmentRegion = zh_CN; hasScannedForEncodings = 0; knownRegions = (zh_CN, en, Base,); mainGroup = {main}; productRefGroup = {products}; projectDirPath = ""; projectRoot = ""; targets = ({target},);')
(project/'project.pbxproj').write_text('// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {};\n\tobjectVersion = 56;\n\tobjects = {\n'+'\n'.join(objects)+'\n\t};\n\trootObject = '+root_id+';\n}\n')
scheme=project/'xcshareddata'/'xcschemes';scheme.mkdir(parents=True,exist_ok=True)
ref=f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="BarPower.app" BlueprintName="BarPower" ReferencedContainer="container:BarPower.xcodeproj"/>'
(scheme/'BarPower.xcscheme').write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
 <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
  <BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{ref}</BuildActionEntry></BuildActionEntries>
 </BuildAction>
 <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"/>
 <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">{ref}</BuildableProductRunnable></LaunchAction>
 <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">{ref}</BuildableProductRunnable></ProfileAction>
 <AnalyzeAction buildConfiguration="Debug"/>
 <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
''')
print('Generated project containing',len(builds),'source files')
