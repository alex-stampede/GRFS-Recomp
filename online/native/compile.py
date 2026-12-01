from pathlib import Path
import re
import subprocess
import sys
root=Path(__file__).resolve().parent
lib=Path(sys.argv[1])
names=("NetDll_WSAStartup", "NetDll_XNetGetEthernetLinkStatus", "NetDll_XNetCreateKey",
       "NetDll_XNetGetTitleXnAddr", "NetDll_XNetRegisterKey", "NetDll_XNetUnregisterKey", "NetDll_bind", "NetDll_sendto",
       "NetDll_recvfrom", "NetDll_setsockopt", "NetDll_WSARecvFrom", "NetDll_WSASendTo", "XMsgStartIORequest",
       "NetDll_XNetXnAddrToInAddr", "NetDll_XNetInAddrToXnAddr", "NetDll_XNetConnect", "NetDll_XNetGetConnectStatus", "XamUserGetXUID", "XamUserGetSigninInfo", "XMsgInProcessCall")
offsets={n:int(a,16) for a,n in re.findall(r'^([0-9a-f]+) T ___imp__(\w+)$',
    subprocess.check_output(['nm','-gU',lib],text=True),re.M)}
anchor=offsets[names[0]]
(root/'runtime_offsets.h').write_text('\n'.join(
    f'extern "C" REX_FUNC(__imp__{n});\ninline constexpr int k{n} = {offsets[n]-anchor};\n'
    f'inline constexpr char n{n}[] = "{n}";' for n in names)+'\n')
sdk=Path('/Users/mac/rexglue-sdk')
includes=('include','thirdparty/simde','thirdparty/fmt/include','thirdparty/spdlog/include')
subprocess.run(['clang++','-std=c++23','-O2','-dynamiclib',*[f'-I{sdk / n}' for n in includes],
                root/'lan_link_probe.cpp',f'-L{lib.parent}','-lrexruntime','-Wl,-rpath,@loader_path','-o',root/'libLANProbe.dylib'],check=True)
