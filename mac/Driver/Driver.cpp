// The glasses as a sound device on the Mac, in Sound settings like any headphones:
//
// - "SuperAir Glasses" plays: what the Mac mixes for it (after its own volume and mute) goes as
//   16-bit stereo over UDP on this Mac to the SuperAir app, which sends it to the Flip.
// - "SuperAir Glasses Mic" records: the SuperAir app sends the glasses' microphone here, 16-bit
//   mono, over UDP on this Mac, and it is played out of a short cushion against Wi-Fi's jitter.
//
// Nothing leaves this Mac from here: the app does the network, the driver only the sound.
// Built on libASPL (MIT), the way the MiniMate driver is.

#include <aspl/Driver.hpp>

#include <CoreAudio/AudioServerPlugIn.h>
#include <arpa/inet.h>
#include <array>
#include <cstring>
#include <memory>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

namespace {

constexpr UInt32 SampleRate = 48000;
constexpr UInt32 GlassesChannels = 2;
constexpr UInt32 MicChannels = 1;
// The app listens on the first, the driver on the second; both on 127.0.0.1 only.
constexpr uint16_t GlassesPort = 47828;
constexpr uint16_t MicPort = 47829;

int connectedSocket(uint16_t port)
{
    const int fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (fd < 0) return -1;
    sockaddr_in address {};
    address.sin_family = AF_INET;
    address.sin_port = htons(port);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(fd, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0) {
        close(fd);
        return -1;
    }
    return fd;
}

class GlassesHandler final : public aspl::ControlRequestHandler, public aspl::IORequestHandler
{
public:
    OSStatus OnStartIO() override
    {
        socket_ = connectedSocket(GlassesPort);
        return socket_ < 0 ? kAudioHardwareUnspecifiedError : kAudioHardwareNoError;
    }

    void OnStopIO() override
    {
        if (socket_ >= 0) close(socket_);
        socket_ = -1;
    }

    void OnWriteMixedOutput(const std::shared_ptr<aspl::Stream>&, Float64, Float64,
        const void* bytes, UInt32 bytesCount) override
    {
        // Whole frames per packet (4 bytes each), small enough for any loopback datagram.
        const auto* cursor = static_cast<const UInt8*>(bytes);
        while (socket_ >= 0 && bytesCount > 0) {
            const UInt32 packet = std::min<UInt32>(bytesCount, 1920);
            send(socket_, cursor, packet, MSG_DONTWAIT);
            cursor += packet;
            bytesCount -= packet;
        }
    }

private:
    int socket_ = -1;
};

class MicHandler final : public aspl::ControlRequestHandler, public aspl::IORequestHandler
{
public:
    OSStatus OnStartIO() override
    {
        socket_ = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        if (socket_ < 0) return kAudioHardwareUnspecifiedError;
        sockaddr_in address {};
        address.sin_family = AF_INET;
        address.sin_port = htons(MicPort);
        address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        if (bind(socket_, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0) {
            close(socket_);
            socket_ = -1;
            return kAudioHardwareUnspecifiedError;
        }
        return kAudioHardwareNoError;
    }

    void OnStopIO() override
    {
        if (socket_ >= 0) close(socket_);
        socket_ = -1;
        read_ = write_ = 0;
        primed_ = false;
    }

    void OnReadClientInput(const std::shared_ptr<aspl::Client>&,
        const std::shared_ptr<aspl::Stream>&, Float64, Float64, void* bytes,
        UInt32 bytesCount) override
    {
        std::array<UInt8, 8192> packet {};
        while (socket_ >= 0) {
            const auto received = recv(socket_, packet.data(), packet.size(), MSG_DONTWAIT);
            if (received <= 0) break;
            push(packet.data(), static_cast<size_t>(received));
        }

        auto* destination = static_cast<UInt8*>(bytes);
        // Silent until a cushion has gathered, then played from it; if it ever runs dry, gather
        // again, rather than splicing silence into speech every few milliseconds.
        if (!primed_) {
            if (available() < PrefillBytes) {
                std::memset(destination, 0, bytesCount);
                return;
            }
            primed_ = true;
        }
        if (available() < bytesCount) {
            primed_ = false;
            std::memset(destination, 0, bytesCount);
            return;
        }
        for (size_t copied = 0; copied < bytesCount; ++copied) {
            destination[copied] = ring_[read_];
            read_ = (read_ + 1) % ring_.size();
        }
    }

private:
    // 60 ms of mono 16-bit: longer than Wi-Fi's jitter, short enough not to be heard.
    static constexpr size_t PrefillBytes = (SampleRate * 60 / 1000) * sizeof(SInt16);
    // At most a quarter of a second waiting, so the voice never drifts behind.
    static constexpr size_t MaxBufferedBytes = (SampleRate * 250 / 1000) * sizeof(SInt16);

    size_t available() const { return (write_ + ring_.size() - read_) % ring_.size(); }

    void push(const UInt8* bytes, size_t count)
    {
        for (size_t index = 0; index < count; ++index) {
            const size_t next = (write_ + 1) % ring_.size();
            if (next == read_) read_ = (read_ + 1) % ring_.size();
            ring_[write_] = bytes[index];
            write_ = next;
        }
        while (available() > MaxBufferedBytes) read_ = (read_ + 1) % ring_.size();
    }

    int socket_ = -1;
    std::array<UInt8, SampleRate * sizeof(SInt16)> ring_ {};
    size_t read_ = 0;
    size_t write_ = 0;
    bool primed_ = false;
};

std::shared_ptr<aspl::Driver> createDriver()
{
    auto context = std::make_shared<aspl::Context>();
    auto plugin = std::make_shared<aspl::Plugin>(context);

    aspl::DeviceParameters glassesParameters;
    glassesParameters.Name = "SuperAir Glasses";
    glassesParameters.Manufacturer = "SuperAir";
    glassesParameters.DeviceUID = "dev.superair.audio.glasses";
    glassesParameters.ModelUID = "dev.superair.audio.output";
    glassesParameters.SampleRate = SampleRate;
    glassesParameters.ChannelCount = GlassesChannels;
    glassesParameters.EnableMixing = true;
    auto glasses = std::make_shared<aspl::Device>(context, glassesParameters);
    glasses->AddStreamWithControlsAsync(aspl::Direction::Output);
    auto glassesHandler = std::make_shared<GlassesHandler>();
    glasses->SetControlHandler(glassesHandler);
    glasses->SetIOHandler(glassesHandler);
    plugin->AddDevice(glasses);

    aspl::DeviceParameters micParameters;
    micParameters.Name = "SuperAir Glasses Mic";
    micParameters.Manufacturer = "SuperAir";
    micParameters.DeviceUID = "dev.superair.audio.mic";
    micParameters.ModelUID = "dev.superair.audio.input";
    micParameters.SampleRate = SampleRate;
    micParameters.ChannelCount = MicChannels;
    micParameters.CanBeDefaultForSystemSounds = false;
    auto mic = std::make_shared<aspl::Device>(context, micParameters);
    mic->AddStreamWithControlsAsync(aspl::Direction::Input);
    auto micHandler = std::make_shared<MicHandler>();
    mic->SetControlHandler(micHandler);
    mic->SetIOHandler(micHandler);
    plugin->AddDevice(mic);

    return std::make_shared<aspl::Driver>(context, plugin);
}

} // namespace

extern "C" void* SuperAirAudioEntryPoint(CFAllocatorRef, CFUUIDRef typeUUID)
{
    if (!CFEqual(typeUUID, kAudioServerPlugInTypeUUID)) return nullptr;
    static std::shared_ptr<aspl::Driver> driver = createDriver();
    return driver->GetReference();
}
