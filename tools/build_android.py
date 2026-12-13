"""Assemble the Android project from shared game content and ARM64 libraries."""
from pathlib import Path
import os,shutil,subprocess,sys,zipfile,hashlib
root=Path(__file__).resolve().parents[1]
native=root/'native'
out=root/'build/android'
stage=root/'build/ort'
ndk=Path(os.environ['ANDROID_NDK_HOME'])
llvm=ndk/'toolchains/llvm/prebuilt/windows-x86_64'
if not llvm.exists():
    llvm=ndk
aar=Path(sys.argv[1])
if hashlib.sha256(aar.read_bytes()).hexdigest()!='82048d1f462218adae4ba76477089ab0ba76093d84f733540066db1a8ba6b827':
    raise ValueError('Expected the onnxruntime-android 1.23.2 AAR')
with zipfile.ZipFile(aar) as z:
    for name in z.namelist():
        if name.startswith('headers/') or name=='jni/arm64-v8a/libonnxruntime.so':
            z.extract(name,stage)
libs=stage/'jni/arm64-v8a'
obj=stage/'extension.o'
subprocess.run([llvm/'bin/clang.exe','--target=aarch64-linux-android24','-O2','-fPIC',
                '-fvisibility=hidden','-I'+str(stage/'headers'),'-c',native/'extension.c','-o',obj],check=True)
env=os.environ.copy()
target='aarch64-linux-android'
env['CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER']=str(llvm/'bin/aarch64-linux-android24-clang.cmd')
subprocess.run(['cargo','rustc','--locked','--release','--lib','--target',target,'--',
                '-C','link-arg='+str(obj),'-C','link-arg=-Wl,-z,max-page-size=16384',
                '-C','link-arg=-L'+str(libs),'-C','link-arg=-lonnxruntime'],
               env=env,cwd=native,check=True)
shutil.copytree(root/'game',out,dirs_exist_ok=True,ignore=shutil.ignore_patterns('.godot','export_credentials.cfg'))
shutil.copytree(root/'android/overlay',out,dirs_exist_ok=True)
shutil.copyfile(Path(env.get('CARGO_TARGET_DIR',native/'target'))/target/'release/libgem.so',out/'ai/libgem.so')
shutil.copyfile(libs/'libonnxruntime.so',out/'ai/libonnxruntime.so')
print('Android project:',out)

