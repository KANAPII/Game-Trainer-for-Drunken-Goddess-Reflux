#nullable disable
using System;
using System.Collections.Generic;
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
        // ---------- 数据模型 ----------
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

        // ---------- 字段绑定 ----------
        private readonly Dictionary<string, TextBox> _tb = new Dictionary<string, TextBox>();
        private readonly Dictionary<string, CheckBox> _ck = new Dictionary<string, CheckBox>();
        private readonly Dictionary<string, string> _last = new Dictionary<string, string>();

        private readonly TextBox[] _glassTb = new TextBox[3];
        private int _glassCount;

        private DispatcherTimer _timer;
        private bool _dark;
        private bool _locksSeeded;
        private int _lastTick = -1;
        private DateTime _lastTickAt = DateTime.MinValue;

        private string _cardSig = "";
        private List<CardRow> _allCards = new List<CardRow>();

        public MainWindow()
        {
            InitializeComponent();
            Bridge.Init();

            _tb["coin"] = TxtCoin;       _ck["coin"] = ChkCoin;
            _tb["lp"] = TxtLp;           _ck["lp"] = ChkLp;
            _tb["alc"] = TxtAlc;         _ck["alc"] = ChkAlc;
            _tb["amax"] = TxtAmax;       _ck["amax"] = ChkAmax;
            _tb["fam_alc"] = TxtFamAlc;  _ck["fam_alc"] = ChkFamAlc;
            _tb["fam_amax"] = TxtFamAmax; _ck["fam_amax"] = ChkFamAmax;

            _glassTb[0] = TxtG1; _glassTb[1] = TxtG2; _glassTb[2] = TxtG3;

            foreach (var kv in _tb)
            {
                string key = kv.Key;
                TextBox tb = kv.Value;

                tb.PreviewTextInput += (s, e) => { e.Handled = !e.Text.All(char.IsDigit); };
                KeyDown += (s, e) => { };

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

            // 日志
            Log("UI 已启动，桥接目录: " + Bridge.Dir);

            LoadPrefs();
            if (Environment.GetCommandLineArgs().Contains("--dark")) _dark = true;
            if (_dark) ApplyTheme();

            if (Environment.GetCommandLineArgs().Contains("--cards"))
                Tabs.SelectedIndex = 1;

            _timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(200) };
            _timer.Tick += (s, e) => Tick();
            _timer.Start();

            LoadCards(true);

            // 名称列自动填满剩余宽度（窗口缩放时也跟随）
            DeckList.SizeChanged += (s, e) => FitColumns();
            Loaded += (s, e) => FitColumns();
        }

        private void FitColumns()
        {
            double w = DeckList.ActualWidth - 56 - 52 - 26;
            if (w > 120) ColName.Width = w;
        }

        // ---------- 主题 ----------
        private void BtnTheme_Click(object sender, RoutedEventArgs e)
        {
            _dark = !_dark;
            ApplyTheme();
        }

        private void ApplyTheme()
        {
            var uri = new Uri(_dark ? "/Themes/Dark.xaml" : "/Themes/Light.xaml", UriKind.Relative);
            var dict = (ResourceDictionary)Application.LoadComponent(uri);
            Application.Current.Resources.MergedDictionaries[0] = dict;
            BtnTheme.Content = _dark ? "浅色" : "深色";
            SavePrefs();
        }

        // ---------- 偏好持久化 ----------
        private static string CfgDir { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BCS_Trainer"); } }
        private static string CfgPath { get { return Path.Combine(CfgDir, "ui.cfg"); } }

        private void LoadPrefs()
        {
            try
            {
                if (!File.Exists(CfgPath)) return;
                foreach (string line in File.ReadAllLines(CfgPath))
                    if (line.Trim() == "theme=dark") _dark = true;
            }
            catch { }
        }

        private void SavePrefs()
        {
            try
            {
                Directory.CreateDirectory(CfgDir);
                File.WriteAllText(CfgPath, "theme=" + (_dark ? "dark" : "light"));
            }
            catch { }
        }

        // ---------- 刷新 ----------
        private void BtnRefresh_Click(object sender, RoutedEventArgs e)
        {
            var st = Bridge.ReadState();
            if (st == null) { Log("刷新失败：读不到 state.txt"); return; }
            SyncFields(st, true);
            SyncGlass(st, true);
            LoadCards(true);
            Log("已强制同步一次。");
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

            if (Bridge.WriteCmd(kv))
            {
                _last[key] = v;
                Log(string.Format("下发 #{0}：{1} = {2}{3}", Bridge.Seq, key, v,
                    _ck.ContainsKey(key) && _ck[key].IsChecked == true ? "（锁定）" : ""));
            }
            else Log("写入失败：" + Bridge.LastError);
        }

        private void Commit(string key)
        {
            if (!_tb.ContainsKey(key)) return;
            string v = _tb[key].Text.Trim();
            if (v == "") return;
            if (_last.TryGetValue(key, out string old) && old == v) return;   // 没改就不发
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
            if (Bridge.WriteCmd(kv))
            {
                _last[k] = v;
                Log(string.Format("下发 #{0}：第 {1} 杯 = {2}", Bridge.Seq, i + 1, v));
            }
            else Log("写入失败：" + Bridge.LastError);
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
                TxtLpMax.Text = "上限 " + lpMax;
        }

        private void SyncGlass(Dictionary<string, string> st, bool force)
        {
            string board;
            if (!st.TryGetValue("board", out board) || string.IsNullOrEmpty(board))
            {
                _glassCount = 0;
                for (int i = 0; i < 3; i++)
                {
                    if (!_glassTb[i].IsKeyboardFocusWithin) { _glassTb[i].Text = ""; _glassTb[i].IsEnabled = false; }
                }
                TxtBoardHint.Text = "";
                return;
            }

            string[] parts = board.Split(',');
            _glassCount = parts.Length;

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
            TxtBoardHint.Text = "";
        }

        private void Tick()
        {
            var st = Bridge.ReadState();
            if (st == null)
            {
                TxtStatus.Text = "● 未连接：找不到 state.txt";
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
                    TxtStatus.Text = "● 游戏端无响应";
                    TxtStatus.Foreground = (Brush)FindResource("Bad");
                    return;
                }
            }

            if (alive == 1)
            {
                TxtStatus.Text = fam == 1 ? "● 已连接 · 对局中" : "● 已连接";
                TxtStatus.Foreground = (Brush)FindResource("Ok");
            }
            else
            {
                TxtStatus.Text = "● 已连接，但不在对局";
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
                _locksSeeded = true;   // 放在赋值之后再置位，避免把"还原勾选"当成用户操作下发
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

        // ---------- 卡牌 ----------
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
                    LblCardInfo.Text = "还没有 cards.txt —— 进一局并重启游戏后生成。";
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

                    string[] f = line.Split('|');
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

                // 记住当前选中，重建后恢复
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

                LblCardInfo.Text = string.Format("持有 {0} 张（卡组 {1} 张）。Ctrl/Shift 可多选。",
                    deck.Count, deckCount);
            }
            catch (Exception e)
            {
                LblCardInfo.Text = "读取失败：" + e.Message;
            }
        }

        private void BtnAdd_Click(object sender, RoutedEventArgs e)
        {
            if (_allCards.Count == 0) { LblCardInfo.Text = "没有可添加的卡。"; return; }

            var win = new Window
            {
                Title = "添加卡牌（Ctrl/Shift 多选）",
                Width = 430,
                Height = 520,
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
            var ok = new Button { Content = "确定", Width = 80, Style = (Style)FindResource("BtnAccent") };
            var cancel = new Button { Content = "取消", Width = 80, Style = (Style)FindResource("Btn") };
            ok.Click += (s, ev) => { win.DialogResult = true; };
            cancel.Click += (s, ev) => { win.DialogResult = false; };
            bar.Children.Add(ok);
            bar.Children.Add(cancel);
            Grid.SetRow(bar, 1);
            grid.Children.Add(bar);

            win.Content = grid;

            if (win.ShowDialog() != true) return;
            if (list.SelectedItems.Count == 0) { LblCardInfo.Text = "没有选中的卡。"; return; }

            var paths = new List<string>();
            foreach (var o in list.SelectedItems)
            {
                int i = list.Items.IndexOf(o);
                if (i >= 0 && i < _allCards.Count && _allCards[i].Path != "")
                    paths.Add(_allCards[i].Path);
            }
            if (paths.Count == 0) { LblCardInfo.Text = "选中的卡没有资产路径。"; return; }

            var kv = new Dictionary<string, string>();
            kv["card_add_path"] = string.Join(",", paths);
            if (Bridge.WriteCmd(kv))
                LblCardInfo.Text = string.Format("已请求加入 {0} 张。", paths.Count);
            else
                LblCardInfo.Text = "写入失败：" + Bridge.LastError;
        }

        private void BtnDel_Click(object sender, RoutedEventArgs e)
        {
            var idx = new List<int>();
            foreach (var o in DeckList.SelectedItems) if (o is DeckRow r) idx.Add(r.Index);
            if (idx.Count == 0) { LblCardInfo.Text = "先在列表里选卡（可多选）。"; return; }

            idx.Sort();
            var kv = new Dictionary<string, string>();
            kv["card_remove"] = string.Join(",", idx);
            if (Bridge.WriteCmd(kv))
                LblCardInfo.Text = string.Format("已请求删除 {0} 张。", idx.Count);
            else
                LblCardInfo.Text = "写入失败：" + Bridge.LastError;
        }

        private void BtnDup_Click(object sender, RoutedEventArgs e)
        {
            var paths = new List<string>();
            foreach (var o in DeckList.SelectedItems) if (o is DeckRow r && r.Path != "") paths.Add(r.Path);
            if (paths.Count == 0) { LblCardInfo.Text = "先在列表里选卡（可多选）。"; return; }

            var kv = new Dictionary<string, string>();
            kv["card_add_path"] = string.Join(",", paths);
            if (Bridge.WriteCmd(kv))
                LblCardInfo.Text = string.Format("已请求复制 {0} 张。", paths.Count);
            else
                LblCardInfo.Text = "写入失败：" + Bridge.LastError;
        }

        private void BtnRank_Click(object sender, RoutedEventArgs e)
        {
        }

        // ---------- 日志 ----------
        private void Log(string msg)
        {
            TxtLog.AppendText(DateTime.Now.ToString("HH:mm:ss") + "  " + msg + Environment.NewLine);
            TxtLog.ScrollToEnd();
        }
    }
}
