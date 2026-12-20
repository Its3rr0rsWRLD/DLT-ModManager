// DLT Loader: runs inside the dwmapi.dll proxy, before UE4SS.dll is loaded.
//
// Players install mods as single files in "<game folder>\Mods". Two kinds:
//   - DLT mod package (.dltmod): a plain data file, an archive with trailer "DLTMOD01". The archive's files are paths
//     relative to ue4ss\Mods (e.g. "DLT_Multiplayer/Scripts/main.lua"). Only READ as data, never loaded or run.
//     1.0.0 shipped packages as .dll files (a resource-only stub DLL with the archive appended); those still work, but
//     antivirus machine learning flags "a DLL carrying other DLLs in an overlay" as a dropper (VirusTotal 2/69 on
//     DLT-ModManager.dll, 2026-12-19), so packages are .dltmod from 1.1.0 on. An old .dll package next to a .dltmod
//     of the same name is deleted (only after it parsed as one of our packages).
//   - any other DLL is treated as a UE4SS C++ mod: copied to ue4ss\Mods\<name>\dlls\main.dll.
// Each folder the loader writes gets ".dltloader" (which DLL it came from + its size/time) and "enabled.txt".
// Changed DLL -> its folders are rewritten. DLL removed -> its folders are deleted. Folders without .dltloader
// (other UE4SS mods the player has) are never touched.
// First run: creates the Mods folder and puts the bundled DLT-ModManager.dll in it.
#define WIN32_LEAN_AND_MEAN
#include <Windows.h>
#include <cstdlib>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <set>
#include <string>
#include <vector>

namespace fs = std::filesystem;

namespace
{
    std::ofstream g_log;
    template <typename... A> void logf(const char* fmt, A... a)
    {
        if (!g_log.is_open()) return;
        char buf[1024];
        snprintf(buf, sizeof(buf), fmt, a...);
        g_log << buf << "\n";
        g_log.flush();
    }

    std::string u8(const fs::path& p)
    {
        auto s = p.u8string();
        return std::string(s.begin(), s.end());
    }

    bool read_all(const fs::path& p, std::vector<char>& out)
    {
        std::ifstream f(p, std::ios::binary);
        if (!f) return false;
        f.seekg(0, std::ios::end);
        const auto n = static_cast<size_t>(f.tellg());
        f.seekg(0);
        out.resize(n);
        if (n) f.read(out.data(), static_cast<std::streamsize>(n));
        return static_cast<bool>(f) || n == 0;
    }

    std::string read_text(const fs::path& p)
    {
        std::vector<char> b;
        if (!read_all(p, b)) return {};
        return std::string(b.begin(), b.end());
    }

    bool write_file(const fs::path& p, const char* data, size_t n)
    {
        std::error_code ec;
        fs::create_directories(p.parent_path(), ec);
        std::ofstream f(p, std::ios::binary | std::ios::trunc);
        if (!f) return false;
        if (n) f.write(data, static_cast<std::streamsize>(n));
        return static_cast<bool>(f);
    }

    std::string stamp_of(const fs::path& dll)
    {
        std::error_code ec;
        const auto size = fs::file_size(dll, ec);
        const auto t = fs::last_write_time(dll, ec).time_since_epoch().count();
        return u8(dll.filename()) + "\n" + std::to_string(size) + "\n" + std::to_string(t);
    }

    // a safe relative path: no drive, no root, no "..", no empty parts
    bool safe_rel(const std::string& rel)
    {
        if (rel.empty() || rel.size() > 400 || rel.find(':') != std::string::npos || rel[0] == '/' || rel[0] == '\\') return false;
        size_t start = 0;
        while (start <= rel.size())
        {
            size_t end = rel.find_first_of("/\\", start);
            if (end == std::string::npos) end = rel.size();
            const std::string part = rel.substr(start, end - start);
            if (part.empty() || part == "." || part == "..") return false;
            start = end + 1;
        }
        return true;
    }

    struct Entry { std::string path; size_t off; size_t size; };

    // parses the archive appended to a DLT mod package; false = not a package (or broken)
    bool parse_package(const std::vector<char>& b, std::vector<Entry>& entries)
    {
        static const char MAGIC[8] = {'D', 'L', 'T', 'M', 'O', 'D', '0', '1'};
        if (b.size() < 16 || std::memcmp(b.data() + b.size() - 8, MAGIC, 8) != 0) return false;
        uint64_t psize = 0;
        std::memcpy(&psize, b.data() + b.size() - 16, 8);
        if (psize < 8 || psize > b.size() - 16) return false;
        size_t p = b.size() - 16 - static_cast<size_t>(psize);
        const size_t end = b.size() - 16;
        if (std::memcmp(b.data() + p, "DLTA", 4) != 0) return false;
        uint32_t count = 0;
        std::memcpy(&count, b.data() + p + 4, 4);
        p += 8;
        for (uint32_t i = 0; i < count; ++i)
        {
            if (p + 2 > end) return false;
            uint16_t plen = 0; std::memcpy(&plen, b.data() + p, 2); p += 2;
            if (p + plen + 4 > end) return false;
            std::string path(b.data() + p, plen); p += plen;
            uint32_t size = 0; std::memcpy(&size, b.data() + p, 4); p += 4;
            if (p + size > end) return false;
            if (!safe_rel(path)) return false;
            entries.push_back({path, p, size});
            p += size;
        }
        return true;
    }

    std::string top_folder(const std::string& rel)
    {
        const auto i = rel.find_first_of("/\\");
        return i == std::string::npos ? std::string{} : rel.substr(0, i);
    }

    bool valid_folder_name(const std::string& n)
    {
        if (n.empty() || n.size() > 64) return false;
        for (char c : n) if (!(isalnum(static_cast<unsigned char>(c)) || c == '_' || c == '-' || c == '.')) return false;
        return n != "." && n != ".." && n != "shared" && n != "DLT_Data";
    }

    void finish_folder(const fs::path& dir, const std::string& stamp)
    {
        write_file(dir / "enabled.txt", "", 0);
        write_file(dir / ".dltloader", stamp.data(), stamp.size());
    }

    bool up_to_date(const fs::path& dir, const std::string& stamp)
    {
        return fs::exists(dir / ".dltloader") && read_text(dir / ".dltloader") == stamp;
    }

    bool iequals(std::string a, std::string b)
    {
        if (a.size() != b.size()) return false;
        for (size_t i = 0; i < a.size(); ++i) if (tolower(static_cast<unsigned char>(a[i])) != tolower(static_cast<unsigned char>(b[i]))) return false;
        return true;
    }

    // Loader/UE4SS updates: files under "__win64/" in DLT-ModManager.dll (only that package) replace the files in
    // Binaries\Win64 when they differ. UE4SS isn't loaded yet, so its files are replaced at once; this dwmapi.dll is
    // running, so it is renamed to .old (Windows allows that) and the new one takes over on the next start.
    bool g_restart = false;
    void apply_base_update(const std::vector<char>& b, const std::vector<Entry>& entries, const fs::path& win64, const std::string& stamp)
    {
        const fs::path stampFile = win64 / "ue4ss" / "DLTLoader" / "base.stamp";
        if (read_text(stampFile) == stamp) return;
        size_t changed = 0;
        for (const auto& e : entries)
        {
            if (top_folder(e.path) != "__win64") continue;
            const std::string rel = e.path.substr(8);
            const fs::path target = win64 / fs::u8path(rel);
            std::vector<char> cur;
            if (read_all(target, cur) && cur.size() == e.size && std::memcmp(cur.data(), b.data() + e.off, e.size) == 0) continue;
            std::error_code ec;
            if (iequals(u8(target.filename()), "dwmapi.dll") && target.parent_path() == win64)
            {
                fs::path old = target; old += ".old";
                fs::remove(old, ec);
                fs::rename(target, old, ec);
                if (ec) { logf("  loader update: couldn't move the old dwmapi.dll (%s)", ec.message().c_str()); continue; }
                g_restart = true;
            }
            if (write_file(target, b.data() + e.off, e.size)) { ++changed; logf("  loader update: %s", rel.c_str()); }
        }
        write_file(stampFile, stamp.data(), stamp.size());
        if (changed) logf("loader update applied (%zu files)%s", changed, g_restart ? ", restart needed" : "");
    }

    void install_dll(const fs::path& dll, const fs::path& ueMods, std::set<std::string>& owned)
    {
        const std::string stamp = stamp_of(dll);
        std::vector<char> b;
        if (!read_all(dll, b)) { logf("  %s: can't read", u8(dll.filename()).c_str()); return; }
        std::vector<Entry> entries;
        if (parse_package(b, entries))
        {
            const fs::path win64 = ueMods.parent_path().parent_path();
            if (iequals(u8(dll.stem()), "DLT-ModManager")) apply_base_update(b, entries, win64, stamp);
            std::set<std::string> folders;
            for (const auto& e : entries)
            {
                const std::string f = top_folder(e.path);
                if (f == "__win64") continue;
                if (!valid_folder_name(f)) { logf("  %s: bad folder in package (%s), skipped", u8(dll.filename()).c_str(), e.path.c_str()); return; }
                folders.insert(f);
            }
            for (const auto& f : folders)
            {
                owned.insert(f);
                const fs::path dir = ueMods / fs::u8path(f);
                if (up_to_date(dir, stamp)) continue;
                std::error_code ec;
                fs::remove_all(dir, ec);
                size_t n = 0;
                for (const auto& e : entries)
                {
                    if (top_folder(e.path) != f) continue;
                    if (write_file(ueMods / fs::u8path(e.path), b.data() + e.off, e.size)) ++n;
                }
                finish_folder(dir, stamp);
                logf("  %s -> %s (%zu files)", u8(dll.filename()).c_str(), f.c_str(), n);
            }
            return;
        }
        // not a package: a UE4SS C++ mod (only a real .dll can be one)
        std::wstring ext = dll.extension().wstring();
        for (auto& c : ext) c = static_cast<wchar_t>(towlower(c));
        if (ext != L".dll") { logf("  %s: not a DLT mod package, skipped", u8(dll.filename()).c_str()); return; }
        std::string name = u8(dll.stem());
        for (auto& c : name) if (!(isalnum(static_cast<unsigned char>(c)) || c == '_' || c == '-')) c = '_';
        if (!valid_folder_name(name)) return;
        owned.insert(name);
        const fs::path dir = ueMods / fs::u8path(name);
        if (up_to_date(dir, stamp)) return;
        std::error_code ec;
        fs::remove_all(dir, ec);
        write_file(dir / "dlls" / "main.dll", b.data(), b.size());
        finish_folder(dir, stamp);
        logf("  %s -> %s (C++ mod)", u8(dll.filename()).c_str(), name.c_str());
    }
} // namespace

extern "C" void dlt_sync_mods(const wchar_t* win64Path)
{
    try
    {
        const fs::path win64 = win64Path;
        const fs::path ue = win64 / "ue4ss";
        const fs::path ueMods = ue / "Mods";
        const fs::path game = win64.parent_path().parent_path().parent_path(); // ...\Drug Lord Tycoon
        const fs::path mods = game / "Mods";
        std::error_code ec;
        // In-game update restart (DLTHelper DLTH_Restart): the old game process is still closing and holds its mod
        // files; wait for it (at most 30 s) before installing anything. The variable is cleared for our children.
        wchar_t waitPid[32]{};
        const bool restarted = GetEnvironmentVariableW(L"DLT_WAIT_PID", waitPid, 32) > 0;
        DWORD waited = 0;
        if (restarted)
        {
            SetEnvironmentVariableW(L"DLT_WAIT_PID", nullptr);
            const DWORD pid = static_cast<DWORD>(_wtoi(waitPid));
            if (pid && pid != GetCurrentProcessId())
            {
                if (HANDLE h = OpenProcess(SYNCHRONIZE, FALSE, pid))
                {
                    const DWORD t0 = GetTickCount();
                    WaitForSingleObject(h, 30000);
                    waited = GetTickCount() - t0;
                    CloseHandle(h);
                }
                Sleep(500); // its file handles close a moment after the process ends
            }
        }
        g_log.open(ue / "DLTLoader.log", std::ios::trunc);
        logf("DLT Loader 1.2: mods folder %s", u8(mods).c_str());
        if (restarted) logf("  restarted by an in-game update: waited %u ms for the old game to close", static_cast<unsigned>(waited));

        fs::create_directories(mods, ec); // ships in the zip; made again if someone deleted it
        fs::remove(win64 / "dwmapi.dll.old", ec); // left by a loader update on the previous start
        fs::create_directories(ueMods / "DLT_Data" / "schemas", ec);
        fs::create_directories(ueMods / "DLT_Data" / "settings", ec);

        std::set<std::string> owned;
        if (fs::is_directory(mods, ec))
        {
            std::vector<fs::path> files;
            std::set<std::wstring> packageStems; // lower-case stems of .dltmod files
            for (const auto& it : fs::directory_iterator(mods, ec))
            {
                if (!it.is_regular_file()) continue;
                std::wstring ext = it.path().extension().wstring();
                for (auto& c : ext) c = static_cast<wchar_t>(towlower(c));
                if (ext != L".dll" && ext != L".dltmod") continue;
                if (ext == L".dltmod")
                {
                    std::wstring stem = it.path().stem().wstring();
                    for (auto& c : stem) c = static_cast<wchar_t>(towlower(c));
                    packageStems.insert(stem);
                }
                files.push_back(it.path());
            }
            for (const auto& p : files)
            {
                std::wstring ext = p.extension().wstring(), stem = p.stem().wstring();
                for (auto& c : ext) c = static_cast<wchar_t>(towlower(c));
                for (auto& c : stem) c = static_cast<wchar_t>(towlower(c));
                if (ext == L".dll" && packageStems.count(stem))
                {
                    // the 1.0.0 .dll copy of a package that is now a .dltmod: remove it, but only if it IS our package
                    std::vector<char> b;
                    std::vector<Entry> entries;
                    if (read_all(p, b) && parse_package(b, entries))
                    {
                        std::error_code rec;
                        fs::remove(p, rec);
                        logf("  removed old %s (replaced by its .dltmod)", u8(p.filename()).c_str());
                    }
                    else logf("  %s skipped: a .dltmod with the same name is installed", u8(p.filename()).c_str());
                    continue;
                }
                install_dll(p, ueMods, owned);
            }
        }
        // remove what the loader installed from DLLs that are gone
        for (const auto& it : fs::directory_iterator(ueMods, ec))
        {
            if (!it.is_directory() || !fs::exists(it.path() / ".dltloader")) continue;
            const std::string name = u8(it.path().filename());
            if (owned.count(name)) continue;
            fs::remove_all(it.path(), ec);
            logf("  removed %s (its DLL is gone)", name.c_str());
        }
        // the Mod Manager shows this once in game ("restart the game to finish the update")
        const fs::path notice = ueMods / "DLT_Data" / "loader_update.txt";
        if (g_restart) write_file(notice, "restart", 7);
        else if (fs::exists(notice) && read_text(notice) == "restart") fs::remove(notice, ec); // restarted: done
        logf("done: %zu mod folder(s) active", owned.size());
    }
    catch (const std::exception& e)
    {
        logf("loader error: %s", e.what());
    }
    catch (...)
    {
        logf("loader error");
    }
    if (g_log.is_open()) g_log.close();
}
