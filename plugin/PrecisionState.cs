using System.Numerics;

namespace PrecisionMode;

/// <summary>
/// Precision rectangle sent by the overlay, in macOS global display coordinates
/// (points, origin at the top-left of the main display).
/// </summary>
internal sealed record PrecisionState(bool Active, Vector2 Origin, Vector2 Size)
{
    private static PrecisionState current = new(false, Vector2.Zero, Vector2.Zero);

    public static PrecisionState Current
    {
        get => Volatile.Read(ref current);
        set => Volatile.Write(ref current, value);
    }
}
