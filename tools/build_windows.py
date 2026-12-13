from pathlib import Path
import subprocess,shutil,os
root=Path(__file__).resolve().parents[1]
dest=root/'build/windows/backend'
shutil.copytree(root/'windows/backend',dest,dirs_exist_ok=True)
for name in ('57f6e227f8ac0382-1.onnx','c966ace315d2fa2f-1.onnx'):
    shutil.copyfile(root/'native'/name,dest/'mentor'/name)
for key,exe in [('expert','worker'),('legend','mentor/legend3'),('odds','mentor/odds'),('forecast','mentor/odds3')]:
    crate=root/'native'/key
    cmd=['cargo','build','--release','--bin',key]
    if (crate/'Cargo.lock').exists():
        cmd.append('--locked')
    subprocess.run(cmd,cwd=crate,check=True)
    target=Path(os.environ.get('CARGO_TARGET_DIR',crate/'target'))
    shutil.copyfile(target/'release'/(key+'.exe'),dest/(exe+'.exe'))
    print('Built',exe,flush=True)

