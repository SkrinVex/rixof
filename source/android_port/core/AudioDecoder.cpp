#include "AudioDecoder.h"

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cstdio>
#include <cstring>
#include <fstream>

#if defined(__ANDROID__)
#include <fcntl.h>
#include <media/NdkMediaCodec.h>
#include <media/NdkMediaExtractor.h>
#include <media/NdkMediaFormat.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>
#elif defined(_WIN32)
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mferror.h>
#elif defined(__linux__)
#include <fcntl.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

namespace RoR {
namespace {

constexpr size_t MAX_PCM_BYTES = 128u * 1024u * 1024u; // ~12 min @ 48kHz stereo 16-bit

std::string CleanExt(const std::string& raw)
{
    std::string out;
    for (char c : raw)
    {
        if (std::isalnum(static_cast<unsigned char>(c)) && out.size() < 8)
            out.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(c))));
    }
    return out.empty() ? "bin" : out;
}

std::vector<uint8_t> WrapPcmAsWav(const std::vector<uint8_t>& pcm, int sampleRate, int channels, int bitsPerSample)
{
    if (pcm.empty() || sampleRate <= 0 || channels <= 0 || channels > 8 || (bitsPerSample != 16 && bitsPerSample != 8))
        return {};
    const uint32_t dataSize = static_cast<uint32_t>(std::min<size_t>(pcm.size(), 0x7FFFFFF0u));
    const uint32_t riffSize = 36u + dataSize;
    const uint16_t audioFmt = 1u; // PCM
    const uint16_t ch = static_cast<uint16_t>(channels);
    const uint32_t sr = static_cast<uint32_t>(sampleRate);
    const uint16_t bps = static_cast<uint16_t>(bitsPerSample);
    const uint16_t blockAlign = static_cast<uint16_t>(ch * (bps / 8u));
    const uint32_t byteRate = sr * blockAlign;

    std::vector<uint8_t> wav;
    wav.resize(44u + dataSize);
    auto put16 = [&](size_t off, uint16_t v) {
        wav[off + 0] = static_cast<uint8_t>(v & 0xFFu);
        wav[off + 1] = static_cast<uint8_t>((v >> 8) & 0xFFu);
    };
    auto put32 = [&](size_t off, uint32_t v) {
        wav[off + 0] = static_cast<uint8_t>(v & 0xFFu);
        wav[off + 1] = static_cast<uint8_t>((v >> 8) & 0xFFu);
        wav[off + 2] = static_cast<uint8_t>((v >> 16) & 0xFFu);
        wav[off + 3] = static_cast<uint8_t>((v >> 24) & 0xFFu);
    };

    std::memcpy(wav.data() + 0, "RIFF", 4);
    put32(4, riffSize);
    std::memcpy(wav.data() + 8, "WAVE", 4);
    std::memcpy(wav.data() + 12, "fmt ", 4);
    put32(16, 16u);
    put16(20, audioFmt);
    put16(22, ch);
    put32(24, sr);
    put32(28, byteRate);
    put16(32, blockAlign);
    put16(34, bps);
    std::memcpy(wav.data() + 36, "data", 4);
    put32(40, dataSize);
    std::memcpy(wav.data() + 44, pcm.data(), dataSize);
    return wav;
}

#if defined(__ANDROID__)

std::vector<uint8_t> DecodeAndroid(const uint8_t* data, size_t size, const std::string& ext, const std::string& tempDir)
{
    static std::atomic<uint64_t> s_seq{1};
    const uint64_t id = s_seq.fetch_add(1, std::memory_order_relaxed);
    std::string tmpPath;
    int fd = -1;

#ifdef __NR_memfd_create
    fd = static_cast<int>(syscall(__NR_memfd_create, "rixof_audio", 0));
#endif
    if (fd < 0)
    {
        const std::string dir = tempDir.empty() ? "/data/local/tmp" : tempDir;
        tmpPath = dir + "/rixof_radio_" + std::to_string(getpid()) + "_" + std::to_string(id) + "." + ext;
        fd = open(tmpPath.c_str(), O_RDWR | O_CREAT | O_TRUNC, 0600);
        if (fd < 0)
            return {};
    }

    size_t written = 0;
    while (written < size)
    {
        ssize_t n = write(fd, data + written, size - written);
        if (n <= 0)
        {
            close(fd);
            if (!tmpPath.empty()) unlink(tmpPath.c_str());
            return {};
        }
        written += static_cast<size_t>(n);
    }
    lseek(fd, 0, SEEK_SET);

    AMediaExtractor* extractor = AMediaExtractor_new();
    AMediaCodec* codec = nullptr;
    std::vector<uint8_t> pcm;
    int sampleRate = 44100;
    int channels = 2;

    if (extractor && AMediaExtractor_setDataSourceFd(extractor, fd, 0, static_cast<off64_t>(size)) == AMEDIA_OK)
    {
        const size_t numTracks = AMediaExtractor_getTrackCount(extractor);
        int audioTrack = -1;
        AMediaFormat* fmt = nullptr;
        const char* mime = nullptr;
        for (size_t i = 0; i < numTracks; ++i)
        {
            AMediaFormat* tf = AMediaExtractor_getTrackFormat(extractor, i);
            if (!tf) continue;
            const char* m = nullptr;
            if (AMediaFormat_getString(tf, AMEDIAFORMAT_KEY_MIME, &m) && m && std::strncmp(m, "audio/", 6) == 0)
            {
                audioTrack = static_cast<int>(i);
                fmt = tf;
                mime = m;
                break;
            }
            AMediaFormat_delete(tf);
        }

        if (audioTrack >= 0 && fmt && mime)
        {
            AMediaFormat_getInt32(fmt, AMEDIAFORMAT_KEY_SAMPLE_RATE, &sampleRate);
            AMediaFormat_getInt32(fmt, AMEDIAFORMAT_KEY_CHANNEL_COUNT, &channels);
            AMediaExtractor_selectTrack(extractor, static_cast<size_t>(audioTrack));
            codec = AMediaCodec_createDecoderByType(mime);
            if (codec && AMediaCodec_configure(codec, fmt, nullptr, nullptr, 0) == AMEDIA_OK &&
                AMediaCodec_start(codec) == AMEDIA_OK)
            {
                bool sawInputEOS = false;
                bool sawOutputEOS = false;
                int emptySpin = 0;
                pcm.reserve(std::min<size_t>(size * 8u, 16u * 1024u * 1024u));

                while (!sawOutputEOS && pcm.size() < MAX_PCM_BYTES && emptySpin < 400)
                {
                    if (!sawInputEOS)
                    {
                        ssize_t inIdx = AMediaCodec_dequeueInputBuffer(codec, 5000);
                        if (inIdx >= 0)
                        {
                            size_t bufSize = 0;
                            uint8_t* buf = AMediaCodec_getInputBuffer(codec, static_cast<size_t>(inIdx), &bufSize);
                            ssize_t sampleSize = buf ? AMediaExtractor_readSampleData(extractor, buf, bufSize) : -1;
                            if (sampleSize < 0)
                            {
                                AMediaCodec_queueInputBuffer(codec, static_cast<size_t>(inIdx), 0, 0, 0, AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM);
                                sawInputEOS = true;
                            }
                            else
                            {
                                int64_t pts = AMediaExtractor_getSampleTime(extractor);
                                AMediaCodec_queueInputBuffer(codec, static_cast<size_t>(inIdx), 0, static_cast<size_t>(sampleSize), static_cast<uint64_t>(std::max<int64_t>(0, pts)), 0);
                                AMediaExtractor_advance(extractor);
                            }
                        }
                    }

                    AMediaCodecBufferInfo info{};
                    ssize_t outIdx = AMediaCodec_dequeueOutputBuffer(codec, &info, 5000);
                    if (outIdx >= 0)
                    {
                        emptySpin = 0;
                        if (info.size > 0)
                        {
                            size_t outBufSize = 0;
                            uint8_t* outBuf = AMediaCodec_getOutputBuffer(codec, static_cast<size_t>(outIdx), &outBufSize);
                            if (outBuf && static_cast<size_t>(info.offset + info.size) <= outBufSize)
                            {
                                const size_t take = std::min<size_t>(static_cast<size_t>(info.size), MAX_PCM_BYTES - pcm.size());
                                pcm.insert(pcm.end(), outBuf + info.offset, outBuf + info.offset + take);
                            }
                        }
                        AMediaCodec_releaseOutputBuffer(codec, static_cast<size_t>(outIdx), false);
                        if ((info.flags & AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) != 0)
                            sawOutputEOS = true;
                    }
                    else if (outIdx == AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED)
                    {
                        AMediaFormat* outFmt = AMediaCodec_getOutputFormat(codec);
                        if (outFmt)
                        {
                            AMediaFormat_getInt32(outFmt, AMEDIAFORMAT_KEY_SAMPLE_RATE, &sampleRate);
                            AMediaFormat_getInt32(outFmt, AMEDIAFORMAT_KEY_CHANNEL_COUNT, &channels);
                            AMediaFormat_delete(outFmt);
                        }
                    }
                    else if (outIdx == AMEDIACODEC_INFO_TRY_AGAIN_LATER)
                    {
                        ++emptySpin;
                    }
                }
                AMediaCodec_stop(codec);
            }
            if (codec) AMediaCodec_delete(codec);
            AMediaFormat_delete(fmt);
        }
    }

    if (extractor) AMediaExtractor_delete(extractor);
    close(fd);
    if (!tmpPath.empty()) unlink(tmpPath.c_str());

    return WrapPcmAsWav(pcm, sampleRate, channels, 16);
}

#elif defined(_WIN32)

std::vector<uint8_t> DecodeWindows(const uint8_t* data, size_t size, const std::string& ext)
{
    static std::atomic<uint64_t> s_seq{1};
    wchar_t tempDirW[MAX_PATH] = {};
    if (GetTempPathW(MAX_PATH, tempDirW) == 0)
        return {};
    const uint64_t id = s_seq.fetch_add(1, std::memory_order_relaxed);
    std::wstring extW(ext.begin(), ext.end());
    std::wstring tmpPath = std::wstring(tempDirW) + L"rixof_radio_" + std::to_wstring(GetCurrentProcessId()) + L"_" + std::to_wstring(id) + L"." + extW;

    HANDLE hFile = CreateFileW(tmpPath.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_TEMPORARY, nullptr);
    if (hFile == INVALID_HANDLE_VALUE)
        return {};
    size_t written = 0;
    while (written < size)
    {
        DWORD chunk = static_cast<DWORD>(std::min<size_t>(size - written, 1024u * 1024u));
        DWORD outW = 0;
        if (!WriteFile(hFile, data + written, chunk, &outW, nullptr) || outW == 0)
        {
            CloseHandle(hFile);
            DeleteFileW(tmpPath.c_str());
            return {};
        }
        written += outW;
    }
    CloseHandle(hFile);

    HRESULT hrCom = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    const bool didCom = SUCCEEDED(hrCom);
    const bool didMf = SUCCEEDED(MFStartup(MF_VERSION, MFSTARTUP_LITE));

    std::vector<uint8_t> pcm;
    int sampleRate = 44100;
    int channels = 2;

    if (didMf)
    {
        IMFSourceReader* reader = nullptr;
        if (SUCCEEDED(MFCreateSourceReaderFromURL(tmpPath.c_str(), nullptr, &reader)) && reader)
        {
            reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS), FALSE);
            reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM), TRUE);

            IMFMediaType* partial = nullptr;
            if (SUCCEEDED(MFCreateMediaType(&partial)) && partial)
            {
                partial->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
                partial->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_PCM);
                partial->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
                if (SUCCEEDED(reader->SetCurrentMediaType(static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM), nullptr, partial)))
                {
                    IMFMediaType* actual = nullptr;
                    if (SUCCEEDED(reader->GetCurrentMediaType(static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM), &actual)) && actual)
                    {
                        UINT32 sr = 44100, ch = 2;
                        if (SUCCEEDED(actual->GetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, &sr))) sampleRate = static_cast<int>(sr);
                        if (SUCCEEDED(actual->GetUINT32(MF_MT_AUDIO_NUM_CHANNELS, &ch))) channels = static_cast<int>(ch);
                        actual->Release();
                    }

                    pcm.reserve(std::min<size_t>(size * 8u, 16u * 1024u * 1024u));
                    while (pcm.size() < MAX_PCM_BYTES)
                    {
                        DWORD flags = 0;
                        IMFSample* sample = nullptr;
                        HRESULT hr = reader->ReadSample(static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM), 0, nullptr, &flags, nullptr, &sample);
                        if (FAILED(hr) || (flags & MF_SOURCE_READERF_ENDOFSTREAM) != 0)
                        {
                            if (sample) sample->Release();
                            break;
                        }
                        if (sample)
                        {
                            IMFMediaBuffer* buf = nullptr;
                            if (SUCCEEDED(sample->ConvertToContiguousBuffer(&buf)) && buf)
                            {
                                BYTE* ptr = nullptr;
                                DWORD curLen = 0;
                                if (SUCCEEDED(buf->Lock(&ptr, nullptr, &curLen)) && ptr && curLen > 0)
                                {
                                    const size_t take = std::min<size_t>(curLen, MAX_PCM_BYTES - pcm.size());
                                    pcm.insert(pcm.end(), ptr, ptr + take);
                                    buf->Unlock();
                                }
                                buf->Release();
                            }
                            sample->Release();
                        }
                    }
                }
                partial->Release();
            }
            reader->Release();
        }
        MFShutdown();
    }
    if (didCom)
        CoUninitialize();
    DeleteFileW(tmpPath.c_str());

    return WrapPcmAsWav(pcm, sampleRate, channels, 16);
}

#elif defined(__linux__)

std::vector<uint8_t> DecodeLinux(const uint8_t* data, size_t size, const std::string& ext, const std::string& tempDir)
{
    static std::atomic<uint64_t> s_seq{1};
    const uint64_t id = s_seq.fetch_add(1, std::memory_order_relaxed);
    const std::string dir = tempDir.empty() ? "/tmp" : tempDir;
    const std::string tmpPath = dir + "/rixof_radio_" + std::to_string(getpid()) + "_" + std::to_string(id) + "." + ext;

    {
        std::ofstream ofs(tmpPath, std::ios::binary);
        if (!ofs)
            return {};
        ofs.write(reinterpret_cast<const char*>(data), static_cast<std::streamsize>(size));
        if (!ofs.good())
        {
            unlink(tmpPath.c_str());
            return {};
        }
    }

    int pipefd[2] = {-1, -1};
    if (pipe(pipefd) != 0)
    {
        unlink(tmpPath.c_str());
        return {};
    }

    pid_t pid = fork();
    if (pid < 0)
    {
        close(pipefd[0]);
        close(pipefd[1]);
        unlink(tmpPath.c_str());
        return {};
    }
    if (pid == 0)
    {
        close(pipefd[0]);
        dup2(pipefd[1], STDOUT_FILENO);
        close(pipefd[1]);
        int devNull = open("/dev/null", O_WRONLY);
        if (devNull >= 0)
        {
            dup2(devNull, STDERR_FILENO);
            close(devNull);
        }
        // Output raw 16-bit LE stereo 44100 Hz PCM so we can wrap cleanly with exact WAV header sizes
        execlp("ffmpeg", "ffmpeg", "-nostdin", "-v", "error", "-i", tmpPath.c_str(),
               "-vn", "-ac", "2", "-ar", "44100", "-f", "s16le", "-acodec", "pcm_s16le", "pipe:1",
               static_cast<char*>(nullptr));
        _exit(127);
    }

    close(pipefd[1]);
    std::vector<uint8_t> pcm;
    pcm.reserve(std::min<size_t>(size * 8u, 16u * 1024u * 1024u));
    uint8_t buf[16384];
    while (pcm.size() < MAX_PCM_BYTES)
    {
        ssize_t n = read(pipefd[0], buf, std::min(sizeof(buf), MAX_PCM_BYTES - pcm.size()));
        if (n <= 0) break;
        pcm.insert(pcm.end(), buf, buf + n);
    }
    close(pipefd[0]);
    int status = 0;
    waitpid(pid, &status, 0);
    unlink(tmpPath.c_str());

    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0 || pcm.size() < 4)
        return {};
    // Align to 4-byte stereo 16-bit frame boundary
    pcm.resize(pcm.size() & ~size_t(3));
    return WrapPcmAsWav(pcm, 44100, 2, 16);
}

#endif

} // namespace

std::vector<uint8_t> DecodeAudioToWav(
    const uint8_t* data,
    size_t size,
    const std::string& extHint,
    const std::string& tempDir)
{
    if (!data || size < 8)
        return {};
    const std::string ext = CleanExt(extHint);
#if defined(__ANDROID__)
    return DecodeAndroid(data, size, ext, tempDir);
#elif defined(_WIN32)
    (void)tempDir;
    return DecodeWindows(data, size, ext);
#elif defined(__linux__)
    return DecodeLinux(data, size, ext, tempDir);
#else
    (void)ext;
    (void)tempDir;
    return {};
#endif
}

} // namespace RoR
