#!/bin/bash
# Runs build.sh with the tools of Linux: finds everything that isn't about Apple.
set -euo pipefail
B="$1"; T="$RUNNER_TEMP/shim"; mkdir -p "$T"
cat > "$T/xcrun" <<'X'
#!/bin/bash
while [ $# -gt 0 ]; do case "$1" in --sdk) shift 2;; --show-sdk-path) echo /; exit;; --show-sdk-version) echo 0; exit;;
 -f) case "$2" in clang|clang++) command -v "$2";; *) command -v "llvm-$2" || command -v "$2";; esac; exit;; *) shift;; esac; done
X
printf '#!/bin/bash\nnproc\n' > "$T/sysctl"; chmod +x "$T"/*; export PATH="$T:$PATH"
python3 - "$B" "$B.linux" <<'P'
import re,sys
s=open(sys.argv[1]).read()
def r(a,b,n=1):
    global s
    assert s.count(a)>=1,a
    s=s.replace(a,b)
r('FLAGS=(-target "$TARGET" -isysroot "$SYSROOT")','FLAGS=(-fPIC)')
r("system = 'darwin'\nsubsystem = '$SUBSYSTEM'\nkernel = 'xnu'\ncpu_family = 'aarch64'\ncpu = 'arm64'","system = 'linux'\nkernel = 'linux'\ncpu_family = 'x86_64'\ncpu = 'x86_64'")
r('-Dcoretext=enabled -Dasm=enabled','-Drequire-system-font-provider=false -Dasm=disabled')
r('-Denable_asm=true','-Denable_asm=false')
s=re.sub(r'-DCMAKE_SYSTEM_NAME=iOS.*?\\\n.*?\\\n',r'\\\n',s,flags=re.S)
r('--target-os=darwin --arch=arm64','--target-os=linux --arch=x86_64 --disable-x86asm')
r('--enable-optimizations --enable-neon','--enable-optimizations')
r('    --enable-videotoolbox --enable-audiotoolbox \\\n','')
s=re.sub(r'  for item in av1 h263 .*?done\n','',s,flags=re.S)
s=re.sub(r'    CONFIG_AV1_VIDEOTOOLBOX_HWACCEL.*?\n','',s); s=re.sub(r'    CONFIG_H264_VIDEOTOOLBOX_HWACCEL ',r'    ',s)
s=re.sub(r'  grep -[Eq]+ "define HAVE_.*\n','',s)
r('-Dios-gl=$IOS_GL','')
s=re.sub(r'    -Daudiounit=.*?\n','',s); s=re.sub(r'    -Dmacos-.*?\n','',s)
r('step package package\ncat "$WORK/logs/package.log"\nls -l "$OUTPUT"','ls -l "$PREFIX/lib"')
open(sys.argv[2],'w').write(s)
P
# mpv has flags of Apple's linker in the patch
sed -i "s/-Wl,-exported_symbol,_mpv_\*', '-Wl,-headerpad_max_install_names/-Wl,-Bsymbolic/" "$(dirname "$B")/mpv.patch"
bash "$B.linux" iphoneos out.tar.gz
