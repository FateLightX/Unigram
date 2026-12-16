#define UNICODE
#define _UNICODE

#include <windows.h>
#include <shellapi.h>

#include <string>

namespace
{
    std::wstring ModulePath()
    {
        std::wstring buffer(32768, L'\0');
        DWORD length = GetModuleFileNameW(nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
        buffer.resize(length);
        return buffer;
    }

    std::wstring DirectoryOf(const std::wstring& path)
    {
        auto slash = path.find_last_of(L"\\/");
        return slash == std::wstring::npos ? std::wstring() : path.substr(0, slash);
    }

    std::wstring JoinPath(const std::wstring& left, const std::wstring& right)
    {
        if (left.empty())
        {
            return right;
        }

        if (left.back() == L'\\' || left.back() == L'/')
        {
            return left + right;
        }

        return left + L"\\" + right;
    }

    bool FileExists(const std::wstring& path)
    {
        DWORD attributes = GetFileAttributesW(path.c_str());
        return attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY) == 0;
    }

    std::wstring QuoteArgument(const std::wstring& argument)
    {
        if (argument.empty())
        {
            return L"\"\"";
        }

        if (argument.find_first_of(L" \t\n\v\"") == std::wstring::npos)
        {
            return argument;
        }

        std::wstring result = L"\"";
        size_t backslashes = 0;

        for (wchar_t character : argument)
        {
            if (character == L'\\')
            {
                ++backslashes;
            }
            else if (character == L'"')
            {
                result.append(backslashes * 2 + 1, L'\\');
                result.push_back(L'"');
                backslashes = 0;
            }
            else
            {
                result.append(backslashes, L'\\');
                backslashes = 0;
                result.push_back(character);
            }
        }

        result.append(backslashes * 2, L'\\');
        result.push_back(L'"');
        return result;
    }

    DWORD RunAndWait(
        const std::wstring& application,
        std::wstring commandLine,
        const std::wstring& workingDirectory,
        DWORD creationFlags,
        DWORD timeoutMilliseconds)
    {
        STARTUPINFOW startup{};
        startup.cb = sizeof(startup);

        PROCESS_INFORMATION process{};
        if (!CreateProcessW(
                application.c_str(),
                commandLine.data(),
                nullptr,
                nullptr,
                FALSE,
                creationFlags,
                nullptr,
                workingDirectory.c_str(),
                &startup,
                &process))
        {
            return GetLastError();
        }

        DWORD wait = WaitForSingleObject(process.hProcess, timeoutMilliseconds);
        DWORD exitCode = 1;

        if (wait == WAIT_TIMEOUT)
        {
            TerminateProcess(process.hProcess, 1);
        }
        else
        {
            GetExitCodeProcess(process.hProcess, &exitCode);
        }

        CloseHandle(process.hThread);
        CloseHandle(process.hProcess);
        return exitCode;
    }
}

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int)
{
    const std::wstring executable = ModulePath();
    const std::wstring root = DirectoryOf(executable);
    const std::wstring appDirectory = JoinPath(root, L"app");
    const std::wstring appExecutable = JoinPath(appDirectory, L"Telegram.exe");
    const std::wstring updaterScript = JoinPath(appDirectory, L"update.ps1");

    HANDLE updaterMutex = CreateMutexW(nullptr, TRUE, L"Local\\UnigramPortableUpdater");
    const bool canUpdate = updaterMutex != nullptr && GetLastError() != ERROR_ALREADY_EXISTS;

    if (canUpdate && FileExists(updaterScript))
    {
        wchar_t temporaryPath[MAX_PATH + 1]{};
        if (GetTempPathW(MAX_PATH, temporaryPath) != 0)
        {
            const std::wstring temporaryScript = JoinPath(
                temporaryPath,
                L"UnigramUpdater-" + std::to_wstring(GetCurrentProcessId()) + L".ps1");

            DeleteFileW(temporaryScript.c_str());
            if (CopyFileW(updaterScript.c_str(), temporaryScript.c_str(), FALSE))
            {
                wchar_t systemRoot[MAX_PATH + 1]{};
                GetEnvironmentVariableW(L"SystemRoot", systemRoot, MAX_PATH);

                const std::wstring powershell = JoinPath(
                    systemRoot,
                    L"System32\\WindowsPowerShell\\v1.0\\powershell.exe");

                if (FileExists(powershell))
                {
                    const std::wstring commandLine =
                        QuoteArgument(powershell)
                        + L" -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "
                        + QuoteArgument(temporaryScript)
                        + L" -Root "
                        + QuoteArgument(root);

                    RunAndWait(
                        powershell,
                        commandLine,
                        root,
                        CREATE_NO_WINDOW,
                        10 * 60 * 1000);
                }

                DeleteFileW(temporaryScript.c_str());
            }
        }
    }

    if (updaterMutex != nullptr)
    {
        CloseHandle(updaterMutex);
    }

    if (!FileExists(appExecutable))
    {
        MessageBoxW(
            nullptr,
            L"The Unigram app folder is missing. Extract the complete portable ZIP again.",
            L"Unigram Portable",
            MB_OK | MB_ICONERROR);
        return 1;
    }

    int argumentCount = 0;
    LPWSTR* arguments = CommandLineToArgvW(GetCommandLineW(), &argumentCount);
    std::wstring commandLine = QuoteArgument(appExecutable);

    if (arguments != nullptr)
    {
        for (int index = 1; index < argumentCount; ++index)
        {
            commandLine.push_back(L' ');
            commandLine += QuoteArgument(arguments[index]);
        }

        LocalFree(arguments);
    }

    STARTUPINFOW startup{};
    startup.cb = sizeof(startup);

    PROCESS_INFORMATION process{};
    if (!CreateProcessW(
            appExecutable.c_str(),
            commandLine.data(),
            nullptr,
            nullptr,
            FALSE,
            CREATE_UNICODE_ENVIRONMENT,
            nullptr,
            appDirectory.c_str(),
            &startup,
            &process))
    {
        MessageBoxW(
            nullptr,
            L"Failed to start the Unigram app.",
            L"Unigram Portable",
            MB_OK | MB_ICONERROR);
        return 1;
    }

    CloseHandle(process.hThread);
    CloseHandle(process.hProcess);
    return 0;
}
