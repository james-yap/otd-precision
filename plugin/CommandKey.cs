using System.Runtime.InteropServices;

namespace PrecisionMode;

/// <summary>
/// Reads whether Command is held right now, so Cmd bypasses precision mode and the pen can drag the rectangle 1:1.
/// </summary>
internal static class CommandKey
{
    private const int CombinedSessionState = 0;
    private const ulong CommandMask = 0x100000;

    [DllImport("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")]
    private static extern ulong CGEventSourceFlagsState(int stateId);

    public static bool Held => (CGEventSourceFlagsState(CombinedSessionState) & CommandMask) != 0;
}
