// Touchpad force settings: a small window for the applespi-haptic driver's settings.
// Reads and writes HKLM\SYSTEM\CurrentControlSet\Services\MbHaptic\Config; the
// driver re-reads it after every click. Builds with Mono (mcs) or .NET Framework csc.
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Security.Principal;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: System.Reflection.AssemblyTitle("Touchpad force settings")]
[assembly: System.Reflection.AssemblyProduct("applespi-haptic-windows")]
[assembly: System.Reflection.AssemblyVersion("1.1.0.0")]

static class Program
{
	[DllImport("user32.dll")] static extern bool SetProcessDPIAware();

	[STAThread]
	static void Main()
	{
		try { SetProcessDPIAware(); } catch { }
		// The settings live under HKLM: ask for Administrator, as the installer does.
		if (!new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator)) {
			try {
				Process.Start(new ProcessStartInfo(Application.ExecutablePath) { UseShellExecute = true, Verb = "runas" });
			} catch (Win32Exception) {
				// The user said no at the prompt.
			}
			return;
		}
		Application.EnableVisualStyles();
		Application.SetCompatibleTextRenderingDefault(false);
		if (Registry.LocalMachine.OpenSubKey(SettingsForm.ConfigPath) == null) {
			MessageBox.Show("The Force Touch driver is not installed.\n\nRun install.cmd from the applespi-haptic-windows download first.",
				"Touchpad force settings", MessageBoxButtons.OK, MessageBoxIcon.Information);
			return;
		}
		Application.Run(new SettingsForm());
	}
}

class SettingsForm : Form
{
	public const string ServicePath = @"SYSTEM\CurrentControlSet\Services\MbHaptic";
	public const string ConfigPath = ServicePath + @"\Config";
	const string ParamsPath = ServicePath + @"\Parameters";

	const int DefStrength = 150, DefSoftness = 32, DefPressure = 0;

	CheckBox chkEnabled, chkRelease;
	RadioButton rbTrackpad, rbCustom;
	TrackBar tbPressure, tbStrength, tbSoftness;
	Label lblPressure, lblStrength, lblSoftness, lblLast;
	Timer timer;
	bool loading, warned;
	int lastPresses = -1;

	public SettingsForm()
	{
		Text = "Touchpad force settings";
		FormBorderStyle = FormBorderStyle.FixedDialog;
		MaximizeBox = false;
		MinimizeBox = true;
		StartPosition = FormStartPosition.CenterScreen;
		AutoScaleMode = AutoScaleMode.Dpi;
		AutoSize = true;
		AutoSizeMode = AutoSizeMode.GrowAndShrink;
		Font = SystemFonts.MessageBoxFont;
		Padding = new Padding(12);

		var root = Column();
		Controls.Add(root);

		chkEnabled = new CheckBox { Text = "Click when I press the trackpad", AutoSize = true };
		chkEnabled.CheckedChanged += (s, e) => { Save("enabled", chkEnabled.Checked ? 1 : 0); UpdateEnabled(); };
		root.Controls.Add(chkEnabled);

		// How hard to press
		var gPress = Group("How hard to press for a click");
		var cPress = Column();
		gPress.Controls.Add(cPress);
		rbTrackpad = new RadioButton { Text = "Let the trackpad decide (its built-in point, about 128)", AutoSize = true };
		rbCustom = new RadioButton { Text = "Choose my own:", AutoSize = true };
		rbTrackpad.CheckedChanged += (s, e) => SavePressure();
		rbCustom.CheckedChanged += (s, e) => SavePressure();
		cPress.Controls.Add(rbTrackpad);
		cPress.Controls.Add(rbCustom);
		tbPressure = Slider(30, 350, 10);
		tbPressure.ValueChanged += (s, e) => { if (!loading) { rbCustom.Checked = true; SavePressure(); } };
		lblPressure = new Label { AutoSize = true };
		cPress.Controls.Add(Row(tbPressure, lblPressure));
		var presets = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = new Padding(0) };
		presets.Controls.Add(Preset("Light", 90));
		presets.Controls.Add(Preset("Medium", 128));
		presets.Controls.Add(Preset("Firm", 200));
		cPress.Controls.Add(presets);
		lblLast = new Label { AutoSize = true, Text = "Press the trackpad to see how hard you press.", ForeColor = SystemColors.GrayText, Margin = new Padding(3, 6, 3, 3) };
		cPress.Controls.Add(lblLast);
		root.Controls.Add(gPress);

		// Feel
		var gFeel = Group("How the click feels");
		var cFeel = Column();
		gFeel.Controls.Add(cFeel);
		cFeel.Controls.Add(new Label { Text = "Strength", AutoSize = true });
		tbStrength = Slider(0, 255, 15);
		lblStrength = new Label { AutoSize = true };
		tbStrength.ValueChanged += (s, e) => { lblStrength.Text = tbStrength.Value.ToString(); Save("strength", tbStrength.Value); };
		cFeel.Controls.Add(Row(tbStrength, lblStrength));
		cFeel.Controls.Add(new Label { Text = "Softness (higher is softer)", AutoSize = true });
		tbSoftness = Slider(0, 255, 15);
		lblSoftness = new Label { AutoSize = true };
		tbSoftness.ValueChanged += (s, e) => { lblSoftness.Text = tbSoftness.Value.ToString(); Save("softness", tbSoftness.Value); };
		cFeel.Controls.Add(Row(tbSoftness, lblSoftness));
		chkRelease = new CheckBox { Text = "Lighter tick when I let go", AutoSize = true };
		chkRelease.CheckedChanged += (s, e) => Save("release", chkRelease.Checked ? 1 : 0);
		cFeel.Controls.Add(chkRelease);
		root.Controls.Add(gFeel);

		root.Controls.Add(new Label { Text = "Changes apply from your next click.", AutoSize = true, ForeColor = SystemColors.GrayText, Margin = new Padding(3, 6, 3, 6) });

		var buttons = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Anchor = AnchorStyles.Right, Margin = new Padding(0) };
		var bDefaults = new Button { Text = "Defaults", AutoSize = true };
		bDefaults.Click += (s, e) => ResetDefaults();
		var bClose = new Button { Text = "Close", AutoSize = true };
		bClose.Click += (s, e) => Close();
		CancelButton = bClose;
		buttons.Controls.Add(bDefaults);
		buttons.Controls.Add(bClose);
		root.Controls.Add(buttons);

		LoadSettings();

		timer = new Timer { Interval = 400 };
		timer.Tick += (s, e) => PollLastPress();
		timer.Start();
	}

	// ---- layout helpers ----
	static FlowLayoutPanel Column()
	{
		return new FlowLayoutPanel { FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Dock = DockStyle.Fill };
	}

	static GroupBox Group(string title)
	{
		return new GroupBox { Text = title, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Padding = new Padding(8), Margin = new Padding(3, 8, 3, 3) };
	}

	static TrackBar Slider(int min, int max, int tick)
	{
		return new TrackBar { Minimum = min, Maximum = max, TickFrequency = tick, SmallChange = 1, LargeChange = tick, Width = 300, AutoSize = true };
	}

	static FlowLayoutPanel Row(Control a, Label b)
	{
		var p = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = new Padding(0) };
		b.Anchor = AnchorStyles.Left;
		b.Margin = new Padding(3, 10, 3, 3);
		b.MinimumSize = new Size(140, 0);
		p.Controls.Add(a);
		p.Controls.Add(b);
		return p;
	}

	Button Preset(string name, int value)
	{
		var b = new Button { Text = name + " (" + value + ")", AutoSize = true };
		b.Click += (s, e) => { rbCustom.Checked = true; tbPressure.Value = value; SavePressure(); };
		return b;
	}

	// ---- registry ----
	static int Read(string path, string name, int def)
	{
		using (var k = Registry.LocalMachine.OpenSubKey(path)) {
			object v = k == null ? null : k.GetValue(name);
			return v is int ? (int)v : def;
		}
	}

	void Save(string name, int value)
	{
		if (loading)
			return;
		try {
			using (var k = Registry.LocalMachine.OpenSubKey(ConfigPath, true))
				k.SetValue(name, value, RegistryValueKind.DWord);
		} catch (Exception ex) {
			if (warned)
				return;
			warned = true;
			MessageBox.Show(this, "Could not save the setting (" + ex.Message + ").\n\nIs the Force Touch driver still installed? Run install.cmd again.",
				Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
		}
	}

	void LoadSettings()
	{
		loading = true;
		chkEnabled.Checked = Read(ConfigPath, "enabled", 1) != 0;
		chkRelease.Checked = Read(ConfigPath, "release", 1) != 0;
		tbStrength.Value = Clamp(Read(ConfigPath, "strength", DefStrength), 0, 255);
		tbSoftness.Value = Clamp(Read(ConfigPath, "softness", DefSoftness), 0, 255);
		int p = Read(ConfigPath, "click_pressure", DefPressure);
		tbPressure.Value = Clamp(p > 0 ? p : 128, tbPressure.Minimum, tbPressure.Maximum);
		rbCustom.Checked = p > 0;
		rbTrackpad.Checked = p <= 0;
		lblStrength.Text = tbStrength.Value.ToString();
		lblSoftness.Text = tbSoftness.Value.ToString();
		loading = false;
		UpdatePressureLabel();
		UpdateEnabled();
	}

	void SavePressure()
	{
		UpdatePressureLabel();
		Save("click_pressure", rbCustom.Checked ? tbPressure.Value : 0);
	}

	void ResetDefaults()
	{
		loading = true;
		chkEnabled.Checked = true;
		chkRelease.Checked = true;
		tbStrength.Value = DefStrength;
		tbSoftness.Value = DefSoftness;
		tbPressure.Value = 128;
		rbTrackpad.Checked = true;
		loading = false;
		Save("enabled", 1);
		Save("release", 1);
		Save("strength", DefStrength);
		Save("softness", DefSoftness);
		Save("click_pressure", 0);
		lblStrength.Text = DefStrength.ToString();
		lblSoftness.Text = DefSoftness.ToString();
		UpdatePressureLabel();
		UpdateEnabled();
	}

	void UpdatePressureLabel()
	{
		int v = tbPressure.Value;
		string feel = v < 105 ? "light" : v <= 150 ? "medium" : v <= 230 ? "firm" : "very firm";
		lblPressure.Text = v + "  (" + feel + ")";
		tbPressure.Enabled = true;
		lblPressure.Enabled = rbCustom.Checked;
	}

	void UpdateEnabled()
	{
		bool on = chkEnabled.Checked;
		tbStrength.Enabled = tbSoftness.Enabled = chkRelease.Enabled = on;
	}

	void PollLastPress()
	{
		int presses = Read(ParamsPath, "presses", -1);
		if (presses == lastPresses)
			return;
		bool first = lastPresses == -1;
		lastPresses = presses;
		int peak = Read(ParamsPath, "last_press_p", -1);
		if (first || peak < 0)
			return;
		lblLast.ForeColor = SystemColors.ControlText;
		lblLast.Text = "Your last press reached " + peak + ".";
	}

	static int Clamp(int v, int lo, int hi) { return v < lo ? lo : v > hi ? hi : v; }
}
