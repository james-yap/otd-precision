using OpenTabletDriver.Plugin;
using OpenTabletDriver.Plugin.Attributes;
using OpenTabletDriver.Plugin.Tablet;

namespace PrecisionMode;

/// <summary>
/// While the bound button is held, the pen maps to the whole display as if precision mode were off.
/// </summary>
[PluginName("Precision Mode: Hold to Bypass")]
public sealed class BypassBinding : IStateBinding
{
    private static volatile bool held;

    public static bool Held => held;

    public void Press(TabletReference tablet, IDeviceReport report) => held = true;

    public void Release(TabletReference tablet, IDeviceReport report) => held = false;
}

/// <summary>
/// While the bound button is held, the rectangle can be dragged with the pen or mouse, and the pen maps to
/// the whole display so it drags the rectangle 1:1.
/// </summary>
[PluginName("Precision Mode: Hold to Drag")]
public sealed class DragBinding : IStateBinding
{
    private static volatile bool held;

    public static bool Held => held;

    public void Press(TabletReference tablet, IDeviceReport report) => Set(true);

    public void Release(TabletReference tablet, IDeviceReport report) => Set(false);

    private static void Set(bool value)
    {
        held = value;
        OverlayBridge.Broadcast();
    }
}
