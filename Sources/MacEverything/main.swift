import MacEverythingApp
#if canImport(MacEverythingPro) && !MACEVERYTHING_FREE_BUILD
import MacEverythingPro
Application.run(appExtension: MacEverythingProExtension())
#else
Application.run()
#endif
