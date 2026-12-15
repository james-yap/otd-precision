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
    private (Vector2 Pen, Vector2 Center, Vector2 ScreenSize)? drag;
    private Vector2 lastPen;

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

        var state = PrecisionState.Current;
        var precision = state.Active && !BypassBinding.Held;
        var canDrag = precision && DragBinding.Held && report is not IProximityReport { NearProximity: false };
        if (!canDrag || report is OutOfRangeReport or ITabletReport { Pressure: 0 })
            drag = null;

        if (report is IAbsolutePositionReport absolute && FindDisplay(absolute.Position) is { } display)
        {
            var (targetOrigin, targetSize) = precision
                ? (state.Origin, state.Size)
                : (state.ScreenOrigin, state.ScreenSize);

            if (targetSize.X > 0 && targetSize.Y > 0)
            {
                var pen = (absolute.Position - display.Position) / new Vector2(display.Width, display.Height);
                if (canDrag && report is ITabletReport { Pressure: > 0 })
                    MoveRectangle(pen, state);

                // Always use the actual rectangle, clamping the cursor to the overlay's screen when the rect overhangs an edge.
                var position = targetOrigin + pen * targetSize;
                if (precision && state.ScreenSize.X > 0 && state.ScreenSize.Y > 0)
                {
                    var min = state.ScreenOrigin;
                    var max = state.ScreenOrigin + state.ScreenSize - new Vector2(0.01f, 0.01f);
                    position = Vector2.Clamp(position, min, max);
                }
                absolute.Position = position + globalToOtd;
            }
        }

        if (report != null)
            Emit?.Invoke(report);
    }

    private void MoveRectangle(Vector2 pen, PrecisionState state)
    {
        // Anchor each stroke once so updates from the overlay never feed back into the drag.
        if (drag is not { } start)
            drag = (pen, state.Origin + state.Size / 2, state.ScreenSize);
        else if (pen != lastPen)
            OverlayBridge.MoveTo(start.Center + (pen - start.Pen) * start.ScreenSize);
        lastPen = pen;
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
