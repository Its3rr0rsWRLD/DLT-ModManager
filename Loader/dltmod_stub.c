/* Resource-only base for DLT mod packages: no entry point, no code. The mod's files are appended to it by
   pack-dltmod.py and read as data by the DLT Loader; Windows never runs anything from a package. */
__declspec(dllexport) const char DLTMOD_PACKAGE[] = "DLT mod package";
