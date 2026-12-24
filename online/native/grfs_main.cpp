#include "generated/default/grfs_init.h"
#include "grfs_app.h"
REX_DEFINE_APP(grfs, GrfsApp::Create)


#if REX_PLATFORM_MAC
#include <strings.h>

extern "C" REX_FUNC(__imp__XexLoadImage) {
  static auto original = reinterpret_cast<PPCFunc*>(dlsym(RTLD_NEXT, "__imp__XexLoadImage"));
  if (!original) {
    std::fputs("GRFS: original XexLoadImage implementation unavailable\n", stderr);
    std::abort();
  }

  // TU3 reloads the gameplay module when leaving its room screen. The
  // front end does not emit ScreenLoaded for the native loading screen.
  if (grfs::online::current_mode.load() != grfs::online::Mode::None && ctx.r3.u32) {
    const auto* path = reinterpret_cast<const char*>(base + ctx.r3.u32);
    const char* filename = path;
    for (const char* ch = path; *ch; ++ch)
      if (*ch == '/' || *ch == '\\' || *ch == ':') filename = ch + 1;
    if (strcasecmp(filename, "AICLASS_X360_F.XEX") == 0 &&
        grfs::options::SetOnlineMode(grfs::online::Mode::None))
      REXLOG_INFO("[GRFS ROOMS] Closed for gameplay module load");
  }

  original(ctx, base);
}
#endif
