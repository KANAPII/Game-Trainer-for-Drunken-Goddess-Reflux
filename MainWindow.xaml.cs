#nullable disable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace wpf_ui
{
    public partial class MainWindow : Window
    {
        public class DeckRow
        {
            public int Index { get; set; }
            public int Id { get; set; }
            public string Name { get; set; } = "";
            public string Path { get; set; } = "";
        }

        public class CardRow
        {
            public int Id { get; set; }
            public string Name { get; set; } = "";
            public string Path { get; set; } = "";
        }

        private readonly Dictionary<string, TextBox> _tb = new Dictionary<string, TextBox>();
        private readonly Dictionary<string, CheckBox> _ck = new Dictionary<string, CheckBox>();
        private readonly Dictionary<string, string> _last = new Dictionary<string, string>();

        private readonly TextBox[] _glassTb = new TextBox[3];

        private DispatcherTimer _timer;
        private bool _dark;
        private bool _locksSeeded;
        private int _lastTick = -1;
        private DateTime _lastTickAt = DateTime.MinValue;

        private string _cardSig = "";
        private List<CardRow> _allCards = new List<CardRow>();

        private int _langSel;
        private bool _suppressLang;

        public MainWindow()
        {
            InitializeComponent();
            Bridge.Init();

            _tb["coin"] = TxtCoin;        _ck["coin"] = ChkCoin;
            _tb["lp"] = TxtLp;            _ck["lp"] = ChkLp;
            _tb["alc"] = TxtAlc;          _ck["alc"] = ChkAlc;
            _tb["amax"] = TxtAmax;        _ck["amax"] = ChkAmax;
            _tb["fam_alc"] = TxtFamAlc;   _ck["fam_alc"] = ChkFamAlc;
            _tb["fam_amax"] = TxtFamAmax; _ck["fam_amax"] = ChkFamAmax;

            _glassTb[0] = TxtG1; _glassTb[1] = TxtG2; _glassTb[2] = TxtG3;

            foreach (var kv in _tb)
            {
                string key = kv.Key;
                TextBox tb = kv.Value;

                tb.PreviewTextInput += (s, e) => { e.Handled = !e.Text.All(char.IsDigit); };
                tb.KeyDown += (s, e) =>
                {
                    if (e.Key == Key.Enter) { Commit(key); e.Handled = true; Keyboard.ClearFocus(); }
                };
                tb.LostFocus += (s, e) => Commit(key);
            }

            for (int i = 0; i < 3; i++)
            {
                int idx = i;
                _glassTb[i].PreviewTextInput += (s, e) => { e.Handled = !e.Text.All(char.IsDigit); };
                _glassTb[i].KeyDown += (s, e) =>
                {
                    if (e.Key == Key.Enter) { CommitGlass(idx); e.Handled = true; Keyboard.ClearFocus(); }
                };
                _glassTb[i].LostFocus += (s, e) => CommitGlass(idx);
            }

            foreach (var kv in _ck)
            {
                string key = kv.Key;
                kv.Value.Checked += (s, e) => { if (_locksSeeded) Push(key); };
                kv.Value.Unchecked += (s, e) => { if (_locksSeeded) Push(key); };
            }

            CmbLang.ItemsSource = new[] { "Auto", "中文", "English", "日本語" };

            LoadPrefs(out bool dark, out int langSel);
            _dark = dark;
            _langSel = langSel;

            var argv = Environment.GetCommandLineArgs();
            if (argv.Contains("--zh")) _langSel = 1;
            else if (argv.Contains("--en")) _langSel = 2;
            else if (argv.Contains("--ja")) _langSel = 3;

            ApplyLanguage(_langSel);
            if (_dark) ApplyTheme();

            if (Environment.GetCommandLineArgs().Contains("--dark")) { _dark = true; ApplyTheme(); }
            if (Environment.GetCommandLineArgs().Contains("--cards")) Tabs.SelectedIndex = 1;

            Log(S("LogStart") + Bridge.Dir);

            _timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(200) };
            _timer.Tick += (s, e) => Tick();
            _timer.Start();

            LoadCards(true);

            DeckList.SizeChanged += (s, e) => FitColumns();
            Loaded += (s, e) => FitColumns();
        }

        private void FitColumns()
        {
            double w = DeckList.ActualWidth - 46 - 52 - 26;
            if (w > 120) ColName.Width = w;
        }

        // ---------- 资源字符串 ----------
        private string S(string key)
        {
            object o = TryFindResource(key);
            return o as string ?? key;
        }

        // ---------- 主题 ----------
        private void BtnTheme_Click(object sender, RoutedEventArgs e)
        {
            _dark = !_dark;
            ApplyTheme();
            SavePrefs();
        }

        private void ApplyTheme()
        {
            var uri = new Uri(_dark ? "/Themes/Dark.xaml" : "/Themes/Light.xaml", UriKind.Relative);
            var dict = (ResourceDictionary)Application.LoadComponent(uri);
            Application.Current.Resources.MergedDictionaries[0] = dict;
            BtnTheme.Content = S(_dark ? "BtnLight" : "BtnDark");
        }

        // ---------- 语言 ----------
        private static string DetectSystem()
        {
            string n = CultureInfo.CurrentUICulture.TwoLetterISOLanguageName.ToLowerInvariant();
            if (n == "zh") return "zh";
            if (n == "ja") return "ja";
            return "en";  
        }

        private void CmbLang_SelectionChanged(object sender, SelectionChangedEventArgs e)
        {
            if (_suppressLang) return;
            if (CmbLang.SelectedIndex < 0) return;
            _langSel = CmbLang.SelectedIndex;
            ApplyLanguage(_langSel);
            SavePrefs();
        }

        private void ApplyLanguage(int sel)
        {
            string code = sel == 1 ? "zh" : sel == 2 ? "en" : sel == 3 ? "ja" : DetectSystem();

            var uri = new Uri("/Strings/" + code + ".xaml", UriKind.Relative);
            var dict = (ResourceDictionary)Application.LoadComponent(uri);
            Application.Current.Resources.MergedDictionaries[1] = dict;

            _suppressLang = true;
            CmbLang.SelectedIndex = sel;
            _suppressLang = false;

            BtnTheme.Content = S(_dark ? "BtnLight" : "BtnDark");
        }

        // ---------- 偏好 ----------
        private static string CfgDir { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BCS_Trainer"); } }
        private static string CfgPath { get { return Path.Combine(CfgDir, "ui.cfg"); } }

        private void LoadPrefs(out bool dark, out int langSel)
        {
            dark = false; langSel = 0;
            try
            {
                if (!File.Exists(CfgPath)) return;
                foreach (string line in File.ReadAllLines(CfgPath))
                {
                    string t = line.Trim();
                    if (t == "theme=dark") dark = true;
                    else if (t.StartsWith("lang=")) { int v; if (int.TryParse(t.Substring(5), out v)) langSel = v; }
                }
            }
            catch { }
        }

        private void SavePrefs()
        {
            try
            {
                Directory.CreateDirectory(CfgDir);
                File.WriteAllText(CfgPath,
                    "theme=" + (_dark ? "dark" : "light") + "\n" + "lang=" + _langSel + "\n");
            }
            catch { }
        }

        // ---------- 刷新 ----------
        private void BtnRefresh_Click(object sender, RoutedEventArgs e)
        {
            var st = Bridge.ReadState();
            if (st == null) { Log(S("StatusDisconnected")); return; }
            SyncFields(st, true);
            SyncGlass(st, true);
            LoadCards(true);
        }

        // ---------- 下发 ----------
        private void Push(string key)
        {
            if (!_tb.ContainsKey(key)) return;
            var kv = new Dictionary<string, string>();
            string v = _tb[key].Text.Trim();
            if (v == "") return;
            kv[key] = v;
            if (_ck.ContainsKey(key))
                kv[key + "_lock"] = _ck[key].IsChecked == true ? "1" : "0";

            if (Bridge.WriteCmd(kv)) _last[key] = v;
            else Log(S("WriteFail") + Bridge.LastError);
        }

        private void Commit(string key)
        {
            if (!_tb.ContainsKey(key)) return;
            string v = _tb[key].Text.Trim();
            if (v == "") return;
            if (_last.TryGetValue(key, out string old) && old == v) return;
            Push(key);
        }

        private void CommitGlass(int i)
        {
            string v = _glassTb[i].Text.Trim();
            if (v == "") return;
            string k = "g" + i;
            if (_last.TryGetValue(k, out string old) && old == v) return;

            var kv = new Dictionary<string, string>();
            kv["glass"] = (i + 1).ToString();
            kv["glass_val"] = v;
            if (Bridge.WriteCmd(kv)) _last[k] = v;
            else Log(S("WriteFail") + Bridge.LastError);
        }

        // ---------- 同步 ----------
        private void SyncFields(Dictionary<string, string> st, bool force)
        {
            foreach (var kv in _tb)
            {
                string v;
                if (!st.TryGetValue(kv.Key, out v)) continue;
                if (v == "-1" || v == "") continue;
                TextBox tb = kv.Value;
                if (!force && tb.IsKeyboardFocusWithin) continue;
                if (tb.Text == v) { _last[kv.Key] = v; continue; }
                tb.Text = v;
                _last[kv.Key] = v;
            }

            string lpMax;
            if (st.TryGetValue("lp_max", out lpMax) && lpMax != "-1")
                TxtLpMax.Text = string.Format(S("MaxFmt"), lpMax);
        }

        private void SyncGlass(Dictionary<string, string> st, bool force)
        {
            string board;
            if (!st.TryGetValue("board", out board) || string.IsNullOrEmpty(board))
            {
                for (int i = 0; i < 3; i++)
                {
                    if (!_glassTb[i].IsKeyboardFocusWithin) { _glassTb[i].Text = ""; _glassTb[i].IsEnabled = false; }
                }
                return;
            }

            string[] parts = board.Split(',');
            for (int i = 0; i < 3; i++)
            {
                if (i >= parts.Length)
                {
                    if (!_glassTb[i].IsKeyboardFocusWithin) { _glassTb[i].Text = ""; _glassTb[i].IsEnabled = false; }
                    continue;
                }
                _glassTb[i].IsEnabled = true;
                string v = parts[i].Trim();
                if (!force && _glassTb[i].IsKeyboardFocusWithin) continue;
                if (_glassTb[i].Text != v) _glassTb[i].Text = v;
                _last["g" + i] = v;
            }
        }

        private void Tick()
        {
            var st = Bridge.ReadState();
            if (st == null)
            {
                TxtStatus.Text = S("StatusDisconnected");
                TxtStatus.Foreground = (Brush)FindResource("Bad");
                return;
            }

            int alive = Int(st, "alive");
            int fam = Int(st, "fam");

            int tick = Int(st, "tick");
            if (tick >= 0)
            {
                if (tick != _lastTick) { _lastTick = tick; _lastTickAt = DateTime.UtcNow; }
                else if ((DateTime.UtcNow - _lastTickAt).TotalSeconds > 4.0)
                {
                    TxtStatus.Text = S("StatusNoResp");
                    TxtStatus.Foreground = (Brush)FindResource("Bad");
                    return;
                }
            }

            if (alive == 1)
            {
                TxtStatus.Text = fam == 1 ? S("StatusInBattle") : S("StatusConnected");
                TxtStatus.Foreground = (Brush)FindResource("Ok");
            }
            else
            {
                TxtStatus.Text = S("StatusNotInBattle");
                TxtStatus.Foreground = (Brush)FindResource("Warn");
            }

            SyncFields(st, false);
            SyncGlass(st, false);

            if (!_locksSeeded)
            {
                string[] keys = { "lock_coin", "lock_lp", "lock_alc", "lock_amax", "lock_fam_alc", "lock_fam_amax" };
                string[] fields = { "coin", "lp", "alc", "amax", "fam_alc", "fam_amax" };
                for (int i = 0; i < keys.Length; i++)
                {
                    string v;
                    if (st.TryGetValue(keys[i], out v) && _ck.ContainsKey(fields[i]))
                        _ck[fields[i]].IsChecked = v == "1";
                }
                _locksSeeded = true;
            }

            LoadCards(false);
        }

        private static int Int(Dictionary<string, string> d, string k)
        {
            string v;
            if (d != null && d.TryGetValue(k, out v))
            {
                int n;
                if (int.TryParse(v, out n)) return n;
            }
            return -1;
        }

        // ---------- cards.txt 解析 ----------
        private static Dictionary<string, string> ParseKv(string line)
        {
            var d = new Dictionary<string, string>();
            foreach (string part in line.Split('|'))
            {
                int i = part.IndexOf('=');
                if (i <= 0) continue;
                d[part.Substring(0, i)] = part.Substring(i + 1);
            }
            return d;
        }

        private static string GetKv(Dictionary<string, string> d, string k)
        {
            string v;
            return d.TryGetValue(k, out v) ? v : "";
        }

        private static int GetIntKv(Dictionary<string, string> d, string k)
        {
            int n;
            return int.TryParse(GetKv(d, k), out n) ? n : -1;
        }

        private void LoadCards(bool force)
        {
            try
            {
                if (!File.Exists(Bridge.CardsPath))
                {
                    LblCardInfo.Text = S("CardNoFile");
                    return;
                }

                string[] lines = File.ReadAllLines(Bridge.CardsPath, Encoding.UTF8);
                string sig = string.Join("\n", lines);
                if (!force && sig == _cardSig) return;
                _cardSig = sig;

                var deck = new List<DeckRow>();
                var all = new List<CardRow>();
                int deckCount = 0;

                foreach (string raw in lines)
                {
                    string line = raw.Trim();
                    if (line.StartsWith("deck=")) { int.TryParse(line.Substring(5), out deckCount); continue; }

                    if (line.StartsWith("D|"))
                    {
                        var kv = ParseKv(line);
                        if (kv.ContainsKey("idx"))
                        {
                            var r = new DeckRow();
                            r.Index = GetIntKv(kv, "idx");
                            r.Id = GetIntKv(kv, "id");
                            r.Name = GetKv(kv, "name");
                            r.Path = GetKv(kv, "path");
                            deck.Add(r);
                        }
                    }
                    else if (line.StartsWith("C|"))
                    {
                        var kv = ParseKv(line);
                        if (kv.ContainsKey("id"))
                        {
                            var c = new CardRow();
                            c.Id = GetIntKv(kv, "id");
                            c.Name = GetKv(kv, "name");
                            c.Path = GetKv(kv, "path");
                            all.Add(c);
                        }
                    }
                }

                _allCards = all;

                var sel = new HashSet<int>();
                foreach (var o in DeckList.SelectedItems) if (o is DeckRow dr) sel.Add(dr.Index);

                DeckList.ItemsSource = null;
                DeckList.ItemsSource = deck;

                if (sel.Count > 0)
                {
                    foreach (var r in deck)
                        if (sel.Contains(r.Index))
                            DeckList.SelectedItems.Add(r);
                }

                LblCardInfo.Text = string.Format(S("CardInfoFmt"), deck.Count, deckCount);
            }
            catch (Exception e)
            {
                LblCardInfo.Text = S("WriteFail") + e.Message;
            }
        }

        private void BtnAdd_Click(object sender, RoutedEventArgs e)
        {
            if (_allCards.Count == 0) { LblCardInfo.Text = S("CardNone"); return; }

            var win = new Window
            {
                Title = S("DlgAddTitle"),
                Width = 440,
                Height = 540,
                Owner = this,
                WindowStartupLocation = WindowStartupLocation.CenterOwner,
                Background = (Brush)FindResource("CardBg"),
            };

            var grid = new Grid { Margin = new Thickness(10) };
            grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var list = new ListBox { SelectionMode = SelectionMode.Extended };
            foreach (var c in _allCards)
                list.Items.Add(string.Format("{0,4}   {1}", c.Id, c.Name));
            list.Background = (Brush)FindResource("InputBg");
            list.Foreground = (Brush)FindResource("TextPrimary");
            list.BorderBrush = (Brush)FindResource("InputBorder");
            Grid.SetRow(list, 0);
            grid.Children.Add(list);

            var bar = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 10, 0, 0) };
            var ok = new Button { Content = S("DlgOk"), Width = 80, Style = (Style)FindResource("BtnAccent") };
            var cancel = new Button { Content = S("DlgCancel"), Width = 80, Style = (Style)FindResource("Btn") };
            ok.Click += (s, ev) => { win.DialogResult = true; };
            cancel.Click += (s, ev) => { win.DialogResult = false; };
            bar.Children.Add(ok);
            bar.Children.Add(cancel);
            Grid.SetRow(bar, 1);
            grid.Children.Add(bar);

            win.Content = grid;

            if (win.ShowDialog() != true) return;
            if (list.SelectedItems.Count == 0) { LblCardInfo.Text = S("CardNone"); return; }

            var paths = new List<string>();
            foreach (var o in list.SelectedItems)
            {
                int i = list.Items.IndexOf(o);
                if (i >= 0 && i < _allCards.Count && _allCards[i].Path != "")
                    paths.Add(_allCards[i].Path);
            }
            if (paths.Count == 0) { LblCardInfo.Text = S("CardNone"); return; }

            var kv = new Dictionary<string, string>();
            kv["card_add_path"] = string.Join(",", paths);
            if (Bridge.WriteCmd(kv))
                LblCardInfo.Text = string.Format(S("CardAddedFmt"), paths.Count);
            else
                LblCardInfo.Text = S("WriteFail") + Bridge.LastError;
        }

        private void BtnDel_Click(object sender, RoutedEventArgs e)
        {
            var idx = new List<int>();
            foreach (var o in DeckList.SelectedItems) if (o is DeckRow r) idx.Add(r.Index);
            if (idx.Count == 0) { LblCardInfo.Text = S("CardSelectFirst"); return; }

            idx.Sort();
            var kv = new Dictionary<string, string>();
            kv["card_remove"] = string.Join(",", idx);
            if (Bridge.WriteCmd(kv))
                LblCardInfo.Text = string.Format(S("CardDeletedFmt"), idx.Count);
            else
                LblCardInfo.Text = S("WriteFail") + Bridge.LastError;
        }

        private void BtnDup_Click(object sender, RoutedEventArgs e)
        {
            var paths = new List<string>();
            foreach (var o in DeckList.SelectedItems) if (o is DeckRow r && r.Path != "") paths.Add(r.Path);
            if (paths.Count == 0) { LblCardInfo.Text = S("CardSelectFirst"); return; }

            var kv = new Dictionary<string, string>();
            kv["card_add_path"] = string.Join(",", paths);
            if (Bridge.WriteCmd(kv))
                LblCardInfo.Text = string.Format(S("CardDupedFmt"), paths.Count);
            else
                LblCardInfo.Text = S("WriteFail") + Bridge.LastError;
        }

        // ---------- 日志 ----------
        private void Log(string msg)
        {
            TxtLog.AppendText(DateTime.Now.ToString("HH:mm:ss") + "  " + msg + Environment.NewLine);
            TxtLog.ScrollToEnd();
        }
    }
}
