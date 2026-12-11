using System.Numerics;
using OpenTabletDriver.Plugin.Attributes;
using OpenTabletDriver.Plugin.DependencyInjection;
using OpenTabletDriver.Plugin.Output;
using OpenTabletDriver.Plugin.Platform.Display;
using OpenTabletDriver.Plugin.Tablet;

namespace PrecisionMode;

/// <summary>
/// Squeezes the display the pen is mapped to into the overlay's precision rectangle, and maps the pen to
/// the overlay's screen when precision mode is off or bypassed.
/// Assumes the tablet is mapped to a whole display in absolute mode.
/// </summary>
[PluginName("Precision Mode")]
public sealed class PrecisionFilter : IPositionedPipelineElement<IDeviceReport>
{
    private IVirtualScreen? virtualScreen;
    private IDisplay[] displays = [];
    private Vector2 globalToOtd;
    /// Hold to Drag was held; stays set until the pen lifts so letting go mid-drag doesn't snap the mapping back.
    private bool dragging;

    public event Action<IDeviceReport>? Emit;

    public PipelinePosition Position => PipelinePosition.PostTransform;

    [Resolved]
    public IVirtualScreen? VirtualScreen
    {
        get => virtualScreen;
        set
        {
            virtualScreen = value;
            displays = value?.Displays.ToArray() ?? [];
            // OTD shifts macOS global coordinates so the top-left-most display starts at 0,0.
            // The main display is listed first and sits at global 0,0, so its OTD position is that shift.
            globalToOtd = displays.Length > 0 ? displays[0].Position : Vector2.Zero;
        }
    }

    public void Consume(IDeviceReport? report)
    {
        OverlayBridge.EnsureStarted();

        dragging = DragBinding.Held || (dragging && report is not ITabletReport { Pressure: 0 });
        var bypassed = BypassBinding.Held || dragging;

        var state = PrecisionState.Current;
        if (report is IAbsolutePositionReport absolute && FindDisplay(absolute.Position) is { } display)
        {
            var (targetOrigin, targetSize) = state.Active && !bypassed
                ? (state.Origin, state.Size)
                : (state.ScreenOrigin, state.ScreenSize);

            if (targetSize.X > 0 && targetSize.Y > 0)
            {
                var displayOrigin = display.Position;
                var displaySize = new Vector2(display.Width, display.Height);
                var targetOtdOrigin = targetOrigin + globalToOtd;
                if (targetOtdOrigin != displayOrigin || targetSize != displaySize)
                    absolute.Position = targetOtdOrigin + (absolute.Position - displayOrigin) / displaySize * targetSize;
            }
        }

        if (report != null)
            Emit?.Invoke(report);
    }

    private IDisplay? FindDisplay(Vector2 point)
    {
        IDisplay? nearest = null;
        var nearestDistance = float.MaxValue;
        foreach (var display in displays)
        {
            var min = display.Position;
            var max = min + new Vector2(display.Width, display.Height);
            var distance = Vector2.DistanceSquared(point, Vector2.Clamp(point, min, max));
            if (distance == 0)
                return display;
            if (distance < nearestDistance)
            {
                nearest = display;
                nearestDistance = distance;
            }
        }
        return nearest;
    }
}
