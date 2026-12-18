"""Check a device IPA before upload. Does not sign or modify the bundle."""
import sys, plistlib, zipfile, pathlib, hashlib, struct
path=pathlib.Path(sys.argv[1])
with zipfile.ZipFile(path) as ipa:
    assert ipa.testzip() is None
    root="Payload/BarPower.app/"
    info=plistlib.loads(ipa.read(root+"Info.plist"))
    assert info["CFBundlePackageType"]=="APPL"
    assert info["CFBundleExecutable"]=="BarPower"
    assert info["CFBundleSupportedPlatforms"]==["iPhoneOS"]
    assert info["CFBundleIdentifier"]=="com.nightoffice.barpower"
    assert info.get('NSCameraUsageDescription')
    assert not info.get("UIRequiresFullScreen")
    sdk=info['DTSDKName'].removeprefix("iphoneos")
    assert tuple(map(int,sdk.split(".")[:2])) >= (27,1), "Duo needs iOS 27.1 SDK or later"
    print("Duo SDK",sdk)

    assert root+"Assets.car" in ipa.namelist()
    b=ipa.read(root+info["CFBundleExecutable"])
    assert struct.unpack_from('<II',b)==(0xfeedfacf,0x0100000c), "Expected arm64 iOS Mach-O"
    assert struct.unpack_from('<I',b,12)[0]==2
    assert not any(n.endswith(('.p12','.key','.mobileprovision')) for n in ipa.namelist())
    print('Verified iOS arm64:',info['CFBundleShortVersionString'],info['CFBundleVersion'],len(b))
    print('sha256',hashlib.sha256(path.read_bytes()).hexdigest())
