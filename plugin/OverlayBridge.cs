using System.Globalization;
using System.Net.Sockets;
using System.Numerics;
using System.Text.Json;
using System.Text.Unicode;
using System.Threading.Channels;
using OpenTabletDriver.Plugin;

namespace PrecisionMode;

/// <summary>
/// Unix socket server the overlay app connects to. Each line is a JSON object.
/// Overlay to plugin: <c>{"active":true,"rect":[x,y,width,height],"screen":[x,y,width,height]}</c> in macOS global display coordinates.
/// Plugin to overlay: <c>{"drag":true}</c> whenever the Hold to Drag binding changes, and on connect.
/// During pen drags, <c>{"center":[x,y]}</c> proposes a new rectangle center in the same coordinates.
/// </summary>
internal static class OverlayBridge
{
    private const string LogGroup = "Precision Mode";

    public static readonly string SocketPath = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
        "Library", "Application Support", "otd-precision", "bridge.sock");

    private static int started;
    private static readonly List<Stream> clients = [];
    // Never block tablet input on the overlay. Each center supersedes any unsent position.
    private static readonly Channel<Vector2> moves = Channel.CreateBounded<Vector2>(
        new BoundedChannelOptions(1) { FullMode = BoundedChannelFullMode.DropOldest, SingleReader = true });

    public static void MoveTo(Vector2 center) => moves.Writer.TryWrite(center);

    private static async Task SendMoves()
    {
        var line = new byte[96];
        await foreach (var center in moves.Reader.ReadAllAsync())
        {
            if (Utf8.TryWrite(line, CultureInfo.InvariantCulture,
                $"{{\"center\":[{center.X},{center.Y}]}}\n", out var length))
                Broadcast(line.AsSpan(0, length));
        }
    }

    /// <summary>Tells every connected overlay whether the Hold to Drag binding is held.</summary>
    public static void Broadcast() => Broadcast(DragMessage);

    private static ReadOnlySpan<byte> DragMessage => DragBinding.Held ? "{\"drag\":true}\n"u8 : "{\"drag\":false}\n"u8;

    private static void Broadcast(ReadOnlySpan<byte> line)
    {
        lock (clients)
        {
            for (var i = clients.Count - 1; i >= 0; i--)
                Send(clients[i], line);
        }
    }

    /// <summary>Call with <see cref="clients"/> locked.</summary>
    private static void Send(Stream client, ReadOnlySpan<byte> line)
    {
        try
        {
            client.Write(line);
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException)
        {
            clients.Remove(client);
        }
    }

    public static void EnsureStarted()
    {
        if (Volatile.Read(ref started) == 0 && Interlocked.Exchange(ref started, 1) == 0)
        {
            _ = SendMoves();
            new Thread(Listen) { IsBackground = true, Name = "Precision Mode bridge" }.Start();
        }
    }

    private static void Listen()
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(SocketPath)!);
            File.Delete(SocketPath);

            using var listener = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            listener.Bind(new UnixDomainSocketEndPoint(SocketPath));
            listener.Listen(4);
            Log.Write(LogGroup, $"Listening for the overlay on {SocketPath}");

            while (true)
            {
                var client = listener.Accept();
                new Thread(() => Serve(client)) { IsBackground = true, Name = "Precision Mode client" }.Start();
            }
        }
        catch (Exception e)
        {
            Log.Write(LogGroup, $"Overlay bridge stopped: {e.Message}", LogLevel.Error);
        }
    }

    private static void Serve(Socket client)
    {
        var stream = new NetworkStream(client, ownsSocket: true);
        lock (clients)
        {
            clients.Add(stream);
            Send(stream, DragMessage);
        }
        try
        {
            using var reader = new StreamReader(stream);
            while (reader.ReadLine() is { } line)
                Apply(line);
        }
        catch (IOException)
        {
        }
        bool disconnectedAll;
        lock (clients)
        {
            clients.Remove(stream);
            disconnectedAll = clients.Count == 0;
        }

        // Without the overlay the rectangle is invisible, so stop remapping the pen.
        if (disconnectedAll)
            PrecisionState.Current = PrecisionState.Inactive;
    }

    private static void Apply(string line)
    {
        try
        {
            using var doc = JsonDocument.Parse(line);
            var root = doc.RootElement;
            var (origin, size) = ReadRect(root.GetProperty("rect"));
            var (screenOrigin, screenSize) = root.TryGetProperty("screen", out var screen)
                ? ReadRect(screen)
                : (Vector2.Zero, Vector2.Zero);
            PrecisionState.Current = new PrecisionState(
                root.GetProperty("active").GetBoolean(),
                origin,
                size,
                screenOrigin,
                screenSize);
        }
        catch (Exception e) when (e is JsonException or KeyNotFoundException or InvalidOperationException or IndexOutOfRangeException or FormatException)
        {
            Log.Write(LogGroup, $"Ignoring malformed overlay message: {line}", LogLevel.Warning);
        }
    }

    private static (Vector2 Origin, Vector2 Size) ReadRect(JsonElement rect) => (
        new Vector2(rect[0].GetSingle(), rect[1].GetSingle()),
        new Vector2(rect[2].GetSingle(), rect[3].GetSingle())
    );
}
