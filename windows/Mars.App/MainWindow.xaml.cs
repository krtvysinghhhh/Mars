using Mars.Core.Services;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace Mars.App;

public sealed partial class MainWindow : Window
{
    private const string CurrentVersion = "0.3.0";
    private const int CurrentBuild = 300;

    private readonly MarsBackendClient _backend = new();
    private readonly WindowsUpdateService _updater = new();
    private CancellationTokenSource? _activeTurnCts;

    public MainWindow()
    {
        InitializeComponent();
        ExtendsContentIntoTitleBar = true;
        GreetingText.Text = $"How can I help, {Environment.UserName}?";
        BackendStatusText.Text = File.Exists(_backend.ExecutablePath)
            ? "mars-core ready"
            : "mars-core.exe not bundled";
        _ = CheckUpdatesAsync(userInitiated: false);
    }

    private async void NavView_SelectionChanged(NavigationView sender, NavigationViewSelectionChangedEventArgs args)
    {
        if (args.IsSettingsSelected)
        {
            ShowSection("Settings", BuildSettingsSummary(), showSettingsControls: true);
            return;
        }
        var tag = (args.SelectedItem as NavigationViewItem)?.Tag?.ToString() ?? "Chat";
        if (tag == "Chat")
        {
            ChatPanel.Visibility = Visibility.Visible;
            SectionPanel.Visibility = Visibility.Collapsed;
            return;
        }

        if (tag == "Models")
        {
            ShowSection("Models & Providers", "Loading provider catalog from mars-core...", showSettingsControls: false);
            try
            {
                var res = await _backend.RunAsync(["providers"]);
                SectionBody.Text = res.ExitCode == 0
                    ? $"Loaded provider catalog ({res.Stdout.Length} bytes) from shared Rust mars-core."
                    : $"Provider check failed: {res.Stderr}";
            }
            catch (Exception ex)
            {
                SectionBody.Text = ex.Message;
            }
            return;
        }

        if (tag == "Terminal")
        {
            var shells = WindowsEnvironmentService.DiscoverShells();
            var list = shells.Count == 0
                ? "No compatible Windows shells found."
                : string.Join("\n", shells.Select(s => $"• {s.Name} ({s.ExecutablePath})"));
            ShowSection("Terminal (ConPTY)", $"Discovered shells:\n{list}", showSettingsControls: false);
            return;
        }

        ShowSection(tag, $"Shared Rust mars-core workspace module: {tag}.", showSettingsControls: false);
    }

    private void ShowSection(string title, string body, bool showSettingsControls)
    {
        ChatPanel.Visibility = Visibility.Collapsed;
        SectionPanel.Visibility = Visibility.Visible;
        SectionTitle.Text = title;
        SectionBody.Text = body;
        SettingsControlsPanel.Visibility = showSettingsControls ? Visibility.Visible : Visibility.Collapsed;
    }

    private string BuildSettingsSummary()
    {
        var hw = WindowsEnvironmentService.DetectHardware();
        return $"Version: {CurrentVersion} (build {CurrentBuild})\n"
             + $"Architecture: {hw.Architecture} · {hw.LogicalCores} cores · {hw.TotalMemoryMb} MB RAM\n"
             + $"Local inference backend: {hw.RecommendedInferenceBackend}\n"
             + $"Update feed: {WindowsUpdateService.DefaultFeedUrl}";
    }

    private void ComposerInput_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter)
        {
            var shift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift);
            if (!shift.HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down))
            {
                e.Handled = true;
                _ = SendCurrentPromptAsync();
            }
        }
    }

    private void SendMessage_Click(object sender, RoutedEventArgs e) => _ = SendCurrentPromptAsync();

    private void StopGeneration_Click(object sender, RoutedEventArgs e)
    {
        _activeTurnCts?.Cancel();
    }

    private async Task SendCurrentPromptAsync()
    {
        var prompt = ComposerInput.Text.Trim();
        if (string.IsNullOrEmpty(prompt) || _activeTurnCts is not null) return;

        ComposerInput.Text = string.Empty;
        WelcomePanel.Visibility = Visibility.Collapsed;
        TranscriptScroll.Visibility = Visibility.Visible;
        TranscriptText.Text += $"You: {prompt}\n\n";

        _activeTurnCts = new CancellationTokenSource();
        _updater.Activity.Set(MarsActivityKind.AiStreaming, true);
        StopButton.Visibility = Visibility.Visible;
        SendButton.IsEnabled = false;
        try
        {
            var result = await _backend.RunAsync(
                ["doctor"],
                onStdoutLine: line => DispatcherQueue.TryEnqueue(() => TranscriptText.Text += line + "\n"),
                cancellationToken: _activeTurnCts.Token);
            if (result.Cancelled)
            {
                TranscriptText.Text += "[Generation cancelled]\n\n";
            }
        }
        catch (Exception ex)
        {
            TranscriptText.Text += $"Error: {ex.Message}\n\n";
        }
        finally
        {
            _updater.Activity.Set(MarsActivityKind.AiStreaming, false);
            _activeTurnCts.Dispose();
            _activeTurnCts = null;
            StopButton.Visibility = Visibility.Collapsed;
            SendButton.IsEnabled = true;
        }
    }

    private void CheckUpdates_Click(object sender, RoutedEventArgs e) => _ = CheckUpdatesAsync(userInitiated: true);

    private void DismissUpdate_Click(object sender, RoutedEventArgs e)
    {
        SidebarUpdateButton.Visibility = Visibility.Collapsed;
        UpdateFlyout.Hide();
    }

    private async Task CheckUpdatesAsync(bool userInitiated)
    {
        try
        {
            var hw = WindowsEnvironmentService.DetectHardware();
            var release = await _updater.CheckForUpdateAsync(CurrentVersion, CurrentBuild, hw.Architecture);
            if (release is not null)
            {
                SidebarUpdateLabel.Text = $"Update v{release.Version}";
                UpdateVersionText.Text = $"Version {CurrentVersion} → {release.Version}";
                UpdateNotesText.Text = release.ReleaseNotes;
                SidebarUpdateButton.Visibility = Visibility.Visible;
                SettingsUpdateStatus.Text = $"Mars {release.Version} is available.";
            }
            else if (userInitiated)
            {
                SettingsUpdateStatus.Text = "Mars is up to date.";
            }
        }
        catch (Exception ex)
        {
            if (userInitiated)
            {
                SettingsUpdateStatus.Text = $"Update check failed: {ex.Message}";
            }
        }
    }
}
