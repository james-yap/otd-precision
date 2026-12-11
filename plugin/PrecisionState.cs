using System.Numerics;

namespace PrecisionMode;

/// <summary>
/// Precision rectangle and its containing screen sent by the overlay, in macOS global display coordinates
/// (points, origin at the top-left of the main display).
/// </summary>
internal sealed record PrecisionState(
    bool Active,
    Vector2 Origin,
    Vector2 Size,
    Vector2 ScreenOrigin,
    Vector2 ScreenSize)
{
    public static readonly PrecisionState Inactive = new(false, Vector2.Zero, Vector2.Zero, Vector2.Zero, Vector2.Zero);

    private static PrecisionState current = Inactive;

    public static PrecisionState Current
    {
        get => Volatile.Read(ref current);
        set => Volatile.Write(ref current, value);
    }
}
