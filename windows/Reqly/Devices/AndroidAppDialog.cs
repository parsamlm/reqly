using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Reqly.Inspector;

namespace Reqly.Devices;

/// <summary>
/// Your Android app, as the Mac's sheet: how your own app's debug builds can trust Reqly's
/// certificate, with a network security config and the manifest attribute that names it, each
/// with Copy, and the config for release builds too, closed at first. The Devices window opens it
/// from its Android emulators page and its phones page.
/// </summary>
public sealed class AndroidAppDialog
{
    private readonly ContentDialog dialog;
    private readonly StackPanel content = new() { Spacing = 12, Padding = new Thickness(0, 0, 12, 0) };
    /// <summary>The dialog's own scroller, which scrolls its content in a short window.</summary>
    private readonly ScrollViewer scroller;
    private readonly Expander releaseBuilds;
    /// <summary>What Release builds too shows when it's open: the words and the config.</summary>
    private readonly StackPanel release = new() { Spacing = 12 };
    /// <summary>Whether opening Release builds too scrolls it into view smoothly: it does, except for the self-check's picture.</summary>
    private bool scrollsSmoothly = true;
    /// <summary>Copies a snippet, and says whether it could.</summary>
    private readonly Func<string, bool> copy;
    /// <summary>What the dialog says, in order, for the self-check.</summary>
    private readonly List<string> words = [];
    /// <summary>The code blocks, by their names for screen readers, and whether each is in Release builds too, for the self-check.</summary>
    private readonly List<(string Name, ScrollViewer Scroller, bool IsInReleaseBuilds)> blocks = [];
    /// <summary>The Copy buttons, by their names for screen readers, and what pressing one does.</summary>
    private readonly Dictionary<string, (Button Button, Func<Task> Press)> copies = [];

    public AndroidAppDialog(XamlRoot root, Func<string, bool> copy)
    {
        this.copy = copy;
        content.Children.Add(Paragraph("Since Android 7, apps trust only the system's certificates. Your app's debug builds can trust Reqly's too, with a network security config. Release builds go on trusting only the system's."));

        content.Children.Add(Heading("Add the config"));
        content.Children.Add(Paragraph($"Save this in your app's resources as `{AndroidAppConfig.Path}`, such as in `app/src/main/res/xml`."));
        content.Children.Add(Code(AndroidAppConfig.DebugBuilds, "network_security_config.xml", "Copy the config"));

        content.Children.Add(Heading("Name it in the manifest"));
        content.Children.Add(Paragraph("In `AndroidManifest.xml`, add this to the `<application>` element:"));
        content.Children.Add(Code(AndroidAppConfig.ManifestAttribute, "Manifest attribute", "Copy the manifest attribute"));
        content.Children.Add(Paragraph(
            "Once your app has a network security config, Android ignores the manifest's `android:usesCleartextTraffic`. If your app sends plain HTTP, as React Native's debug builds do to Metro, allow it in the config instead: More on reqly.net says how.",
            secondary: true));

        content.Children.Add(Heading("Run a debug build"));
        content.Children.Add(Paragraph("Install Reqly's certificate on the device or emulator and point it at Reqly, then run your app's debug build. Its HTTPS requests to the hosts you decrypt then show up in Reqly, decrypted."));
        content.Children.Add(Paragraph(
            $"If your app has a network security config already, add `{AndroidAppConfig.UserCertificates}` to the trust anchors of its `<debug-overrides>`. If it has no `<debug-overrides>`, add the one above.",
            secondary: true));

        // The config that trusts Reqly's certificate in every build, closed at first, as it's for
        // builds you don't publish.
        const string releaseTitle = "Release builds too";
        words.Add(releaseTitle);
        release.Children.Add(Paragraph("To trust Reqly's certificate in release builds as well, use this config instead. Anyone who installs a certificate could then read your app's HTTPS, so keep it out of the builds you publish."));
        release.Children.Add(Code(AndroidAppConfig.AllBuilds, "Release builds config", "Copy the release builds config", isInReleaseBuilds: true));
        releaseBuilds = new Expander
        {
            Header = new TextBlock { Text = releaseTitle, Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"] },
            Content = release,
            IsExpanded = false,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Margin = new Thickness(0, 8, 0, 0),
        };
        AutomationProperties.SetName(releaseBuilds, releaseTitle);
        // It's at the dialog's bottom edge, where its config would open out of sight.
        releaseBuilds.Expanding += (_, _) => BringReleaseBuildsIntoView();
        content.Children.Add(releaseBuilds);

        var footer = new StackPanel { Spacing = 4, Margin = new Thickness(0, 4, 0, 0) };
        footer.Children.Add(Paragraph(
            "Pins your app checks in its own code, such as with OkHttp's CertificatePinner, still apply. Flutter's HTTP client uses neither Android's proxy setting nor these certificates.",
            secondary: true));
        const string more = "More on reqly.net";
        words.Add(more);
        footer.Children.Add(new HyperlinkButton { Content = more, NavigateUri = AndroidAppConfig.Help, Padding = new Thickness(0) });
        content.Children.Add(footer);

        // Its own scroller, as About's license has, so the dialog fits a short window.
        scroller = new ScrollViewer { Content = content, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        dialog = new ContentDialog
        {
            XamlRoot = root,
            Style = (Style)Application.Current.Resources["DefaultContentDialogStyle"],
            Title = "Your Android app",
            Content = scroller,
            CloseButtonText = "Close",
            DefaultButton = ContentDialogButton.Close,
        };
        // Wide enough for the configs' lines beside their Copy buttons. In a narrower window, the
        // dialog is narrower, and the code scrolls sideways.
        dialog.Resources["ContentDialogMaxWidth"] = 640.0;
    }

    /// <summary>
    /// Your Android app…, which opens the dialog over the window the button is in. If the page
    /// takes the button away while the dialog shows, as the phones page does when devices are
    /// turned off, the focus goes to <paramref name="fallback"/>'s control as the dialog closes,
    /// rather than nowhere.
    /// </summary>
    public static Button OpenButton(Func<string, bool> copy, Func<Control?>? fallback = null)
    {
        var button = new Button { Content = "Your Android app…", HorizontalAlignment = HorizontalAlignment.Left };
        button.Click += async (_, _) =>
        {
            if (button.XamlRoot is { } root)
            {
                await new AndroidAppDialog(root, copy).ShowAsync();
                if (!button.IsLoaded && fallback?.Invoke() is { } other)
                {
                    other.Focus(FocusState.Programmatic);
                }
            }
        };
        return button;
    }

    /// <summary>The dialog while it shows, for the self-check.</summary>
    public static AndroidAppDialog? Showing { get; private set; }

    /// <summary>The dialog itself, for the self-check's picture of it.</summary>
    public UIElement View => dialog;

    /// <summary>Shows the dialog, and returns once it closes. Only one dialog shows at a time.</summary>
    public async Task ShowAsync()
    {
        try
        {
            var closed = dialog.ShowAsync().AsTask();
            Showing = this;
            await closed;
        }
        catch (Exception error)
        {
            // Another dialog shows there already.
            AppLog.Write($"your Android app's dialog didn't show: {error.Message}");
        }
        finally
        {
            if (Showing == this)
            {
                Showing = null;
            }
        }
    }

    public void Hide() => dialog.Hide();

    /// <summary>Whether the dialog shows, as one of its window's open popups, for the self-check.</summary>
    public bool IsOpen =>
        dialog.XamlRoot is { } root && Microsoft.UI.Xaml.Media.VisualTreeHelper.GetOpenPopupsForXamlRoot(root).Any(popup => popup.Child == dialog);

    /// <summary>
    /// Opens Release builds too, for the self-check, scrolling it into view at once rather than
    /// smoothly, so the picture shows where it ends up.
    /// </summary>
    public void ShowReleaseBuilds()
    {
        scrollsSmoothly = false;
        releaseBuilds.IsExpanded = true;
    }

    /// <summary>Whether Release builds too is open with all of its config in the dialog's view, for the self-check.</summary>
    public bool ShowsReleaseBuilds()
    {
        if (!releaseBuilds.IsExpanded || release.ActualHeight == 0)
        {
            return false;
        }
        var bounds = release.TransformToVisual(scroller).TransformBounds(new Windows.Foundation.Rect(0, 0, release.ActualWidth, release.ActualHeight));
        return bounds.Top >= -0.5 && bounds.Bottom <= scroller.ViewportHeight + 0.5;
    }

    /// <summary>
    /// Scrolls Release builds too into view once it's laid out open, as at the dialog's bottom edge
    /// its config would open out of sight, with nothing you can see changing.
    /// </summary>
    private void BringReleaseBuildsIntoView()
    {
        void Bring(object? sender, object e)
        {
            if (!releaseBuilds.IsExpanded)
            {
                releaseBuilds.LayoutUpdated -= Bring;
                return;
            }
            // Until then, it's laid out closed, only as tall as its title.
            if (release.ActualHeight == 0 || releaseBuilds.ActualHeight <= release.ActualHeight)
            {
                return;
            }
            releaseBuilds.LayoutUpdated -= Bring;
            releaseBuilds.StartBringIntoView(new BringIntoViewOptions { AnimationDesired = scrollsSmoothly });
        }
        releaseBuilds.LayoutUpdated += Bring;
    }

    /// <summary>
    /// Presses the Copy button with this name for screen readers, as a click does, for the
    /// self-check, and says what the button says then.
    /// </summary>
    public string Press(string name)
    {
        if (!copies.TryGetValue(name, out var found))
        {
            return "no such button";
        }
        _ = found.Press();
        return found.Button.Content as string ?? "";
    }

    /// <summary>What the dialog says, and its code blocks, by their names for screen readers, for the self-check.</summary>
    public string Describe() =>
        $"{dialog.Title} · {string.Join(" | ", words)} · code: {string.Join(", ", blocks.Select(block => block.Name))} · {dialog.CloseButtonText}";

    /// <summary>
    /// How wide the dialog's content is, how much of it is in view, how wide the code blocks are,
    /// and whether each one scrolls sideways, for the self-check. The dialog's own size would be
    /// the whole window's, as it covers the window.
    /// </summary>
    public string Sizes() =>
        $"content {content.ActualWidth:0} wide, {scroller.ViewportHeight:0} of {scroller.ExtentHeight:0} high in view, scrolled to {scroller.VerticalOffset:0} · " +
        string.Join(", ", blocks.Select(block =>
            block.IsInReleaseBuilds && !releaseBuilds.IsExpanded ? $"{block.Name} closed"
            : $"{block.Name} {block.Scroller.ViewportWidth:0} wide, {(block.Scroller.ExtentWidth > block.Scroller.ViewportWidth + 0.5 ? $"scrolls sideways to {block.Scroller.ExtentWidth:0}" : "fits")}"));

    private TextBlock Heading(string text)
    {
        words.Add(text);
        return new TextBlock
        {
            Text = text,
            Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"],
            Margin = new Thickness(0, 8, 0, 0),
        };
    }

    /// <summary>A paragraph that wraps, with the parts between backticks, such as a file's name, in monospace.</summary>
    private TextBlock Paragraph(string text, bool secondary = false)
    {
        var paragraph = new TextBlock { TextWrapping = TextWrapping.Wrap };
        if (secondary)
        {
            paragraph.Foreground = Blocks.Resource("TextFillColorSecondaryBrush");
        }
        var parts = text.Split('`');
        for (var index = 0; index < parts.Length; index++)
        {
            if (parts[index].Length == 0)
            {
                continue;
            }
            var run = new Run { Text = index % 2 == 1 ? Unbroken(parts[index]) : parts[index] };
            if (index % 2 == 1)
            {
                run.FontFamily = Blocks.Mono;
            }
            paragraph.Inlines.Add(run);
        }
        words.Add(string.Concat(parts));
        return paragraph;
    }

    /// <summary>
    /// A file's name or a bit of code that a line doesn't break at its spaces or after its -, as the
    /// Mac's sheet keeps it, nor after its /, where Windows breaks a line too, so a path doesn't look
    /// like two names. One too long for a whole line still breaks, as the paragraph wraps.
    /// </summary>
    private static string Unbroken(string code) =>
        code.Replace(" ", "\u00A0").Replace("/", "/\u2060").Replace("-", "-\u2060");

    /// <summary>
    /// A snippet in monospace, which you can select, in a box that scrolls sideways rather than
    /// wrap its lines, and its Copy button beside it.
    /// </summary>
    private Grid Code(string snippet, string name, string copyName, bool isInReleaseBuilds = false)
    {
        var text = new TextBlock
        {
            Text = snippet,
            FontFamily = Blocks.Mono,
            FontSize = 12,
            TextWrapping = TextWrapping.NoWrap,
            IsTextSelectionEnabled = true,
            Padding = new Thickness(12, 10, 12, 12),
        };
        var scroller = new ScrollViewer
        {
            Content = text,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollMode = ScrollMode.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollMode = ScrollMode.Disabled,
        };
        AutomationProperties.SetName(scroller, name);
        blocks.Add((name, scroller, isInReleaseBuilds));
        var frame = new Border
        {
            Background = Blocks.Resource("ControlFillColorSecondaryBrush"),
            CornerRadius = new CornerRadius(8),
            Child = scroller,
        };
        var button = CopyButton(copyName, snippet);
        var line = new Grid { ColumnSpacing = 8 };
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        line.Children.Add(frame);
        Grid.SetColumn(button, 1);
        line.Children.Add(button);
        return line;
    }

    /// <summary>
    /// Copy, named for what it copies: it puts the snippet on the clipboard as it is, then says
    /// Copied for a moment, as the crash report's Copy does, and tells screen readers so. If
    /// another app holds the clipboard, it says Couldn't copy instead.
    /// </summary>
    private Button CopyButton(string name, string snippet)
    {
        // As wide as Copied, so the button and the code beside it keep their widths as it changes.
        var button = new Button { Content = "Copy", MinWidth = 84, VerticalAlignment = VerticalAlignment.Top };
        AutomationProperties.SetName(button, name);
        var presses = 0;
        async Task PressAsync()
        {
            var says = copy(snippet) ? "Copied" : "Couldn't copy";
            var press = ++presses;
            button.Content = says;
            // The button's peer: the one it has, or one made now if a screen reader hasn't asked for it yet.
            FrameworkElementAutomationPeer.CreatePeerForElement(button)?.RaiseNotificationEvent(
                AutomationNotificationKind.ActionCompleted, AutomationNotificationProcessing.ImportantMostRecent, says, "copy");
            await Task.Delay(TimeSpan.FromSeconds(2));
            // Unless it was pressed again since.
            if (press == presses)
            {
                button.Content = "Copy";
            }
        }
        button.Click += async (_, _) => await PressAsync();
        copies[name] = (button, PressAsync);
        return button;
    }
}
