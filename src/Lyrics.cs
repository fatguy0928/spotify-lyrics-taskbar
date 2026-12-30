using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Runtime.InteropServices;
using Json = System.Collections.Generic.Dictionary<string, object>;
using System.Net;
using System.Net.Http;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

namespace SpotifyBar {
    public sealed class LyricSheet {
        public sealed class Entry { public long Time; public string Text; }
        public Entry[] Lines = new Entry[0];
        public string Status = "暂无同步歌词";
        public bool Retry;

        public int IndexAt(long position) {
            int lo = 0, hi = Lines.Length;
            while (lo < hi) {
                int mid = lo + (hi - lo) / 2;
                if (Lines[mid].Time <= position) lo = mid + 1;
                else hi = mid;
            }
            return lo - 1;
        }
        public string At(long position) {
            int index = IndexAt(position);
            return index < 0 ? "" : Lines[index].Text;
        }
        public static LyricSheet Parse(string lrc) {
            var entries = new List<Entry>();
            var stamp = new Regex(@"\[(\d+):([0-5]\d)(?:[.:](\d{1,3}))?\]");
            long offset = 0;
            Match adjustment = Regex.Match(lrc, @"(?i)\[offset:\s*([+-]?\d+)\s*\]");
            if (adjustment.Success) long.TryParse(adjustment.Groups[1].Value, out offset);
            foreach (string line in lrc.Split('\n')) {
                var stamps = stamp.Matches(line);
                string words = stamp.Replace(line, "").Trim();
                foreach (Match match in stamps) {
                    int minutes;
                    if (!int.TryParse(match.Groups[1].Value, out minutes)) continue;
                    long ms = minutes * 60000L + int.Parse(match.Groups[2].Value) * 1000L
                        + int.Parse(match.Groups[3].Value.PadRight(3, '0')) - offset;
                    entries.Add(new Entry { Time = ms, Text = words });
                }
            }
            return new LyricSheet { Lines = entries.OrderBy(e => e.Time).ToArray() };
        }
    }
    public sealed class MatchResult {
        public string Source, Title, Artist, Id, Token, Raw;
        public long Duration;
        public LyricSheet Sheet;
        public string Label { get { return Title + " · " + Artist; } }
    }
    public sealed class Lookup {
        public MatchResult[] Items = new MatchResult[0];
        public MatchResult Best;
        public string Status = "未找到匹配歌词";
        public bool Retry;
    }
    public static class Lyrics {
        static readonly HttpClient client = CreateClient();
        static HttpClient CreateClient() {
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            var handler = new HttpClientHandler { AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate, UseCookies = false };
            var http = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(7), MaxResponseContentBufferSize = 3 * 1024 * 1024 };
            http.DefaultRequestHeaders.UserAgent.ParseAdd("SpotifyBar-Windows/2.6");
            return http;
        }
        static async Task<object> Get(string url, string referer = null) {
            using (var request = new HttpRequestMessage(HttpMethod.Get, url)) {
                if (referer != null) request.Headers.Referrer = new Uri(referer);
                using (var response = await client.SendAsync(request).ConfigureAwait(false)) {
                    if (response.StatusCode == HttpStatusCode.NotFound) return null;
                    response.EnsureSuccessStatusCode();
                    string text = Encoding.UTF8.GetString(await response.Content.ReadAsByteArrayAsync().ConfigureAwait(false)).Trim();
                    if (text.StartsWith("callback(")) text = text.Substring(9).TrimEnd(';',')');
                    return new JavaScriptSerializer { MaxJsonLength = 3145728 }.DeserializeObject(text);
                }
            }
        }
        static object Field(object node, string key) {
            object value;
            var obj = node as Json;
            return obj != null && obj.TryGetValue(key, out value) ? value : null;
        }
        static string Str(object obj, string key) { return Convert.ToString(Field(obj,key), CultureInfo.InvariantCulture); }
        static long Duration(object obj, string key, int scale) {
            double seconds;
            return double.TryParse(Str(obj,key), NumberStyles.Float, CultureInfo.InvariantCulture, out seconds)
                ? (long)Math.Round(seconds * scale) : 0;
        }
        static IEnumerable<object> Rows(object node) { return node as object[] ?? new object[0]; }
        static string Artists(object row, string key) {
            return string.Join(" / ", Rows(Field(row,key)).Select(a => Str(a,"name")));
        }
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
        static extern int LCMapStringW(uint locale, uint flags, string source, int length, [Out] char[] target, int size);
        static string Simplify(string text) {
            if (string.IsNullOrWhiteSpace(text)) return "";
            var output = new char[text.Length * 2 + 4];
            int count = LCMapStringW(0x0804, 0x02000000, text, text.Length, output, output.Length);
            return count > 0 ? new string(output,0,count) : text;
        }
        static string Key(string value) {
            string text = Simplify(value);
            try { text = text.Normalize(NormalizationForm.FormKC); }
            catch (ArgumentException) { return ""; }
            return Regex.Replace(text.ToLowerInvariant(), @"[^\p{L}\p{N}]+", "");
        }
        static bool SameArtist(string expected, string actual) {
            if (string.IsNullOrWhiteSpace(actual) || string.IsNullOrWhiteSpace(expected)) return false;
            if (Key(expected) == Key(actual)) return true;
            const string separator = @"\s*[,，、/&;；]+\s*";
            return Regex.Split(expected, separator).Select(Key).Where(k => k.Length > 0)
                .Intersect(Regex.Split(actual, separator).Select(Key)).Any();
        }
        static string Escape(string value) { return Uri.EscapeDataString(value ?? ""); }
        static async Task<List<MatchResult>> Search(string source, string query, long duration) {
            var list = new List<MatchResult>();
            string q = Escape(Simplify(query));
            object json;
            switch (source) {
                case "netease":
                    json = await Get("https://music.163.com/api/search/get/web?type=1&offset=0&limit=12&s=" + q, "https://music.163.com/").ConfigureAwait(false);
                    if (Str(json,"code") != "200") throw new InvalidOperationException();
                    foreach (var row in Rows(Field(Field(json,"result"),"songs")))
                        list.Add(new MatchResult { Id=Str(row,"id"), Title=Str(row,"name"), Artist=Artists(row,"artists"), Duration=Duration(row,"duration",1) });
                    break;
                case "qq":
                    json = await Get("https://c.y.qq.com/soso/fcgi-bin/client_search_cp?format=json&p=1&n=12&w=" + q, "https://y.qq.com/").ConfigureAwait(false);
                    if (Str(json,"code") != "0") throw new InvalidOperationException();
                    foreach (var row in Rows(Field(Field(Field(json,"data"),"song"),"list")))
                        list.Add(new MatchResult { Id=Str(row,"songmid"), Title=Str(row,"songname"), Artist=Artists(row,"singer"), Duration=Duration(row,"interval",1000) });
                    break;
                case "kugou":
                    json = await Get("https://lyrics.kugou.com/search?ver=1&man=yes&client=pc&keyword=" + q + "&duration=" + duration).ConfigureAwait(false);
                    if (Str(json,"status") != "200") throw new InvalidOperationException();
                    foreach (var row in Rows(Field(json,"candidates")))
                        list.Add(new MatchResult { Id=Str(row,"id"), Token=Str(row,"accesskey"), Title=Str(row,"song"), Artist=Str(row,"singer"), Duration=Duration(row,"duration",1) });
                    break;
                case "lrclib":
                    json = await Get("https://lrclib.net/api/search?q=" + q).ConfigureAwait(false);
                    foreach (var row in Rows(json))
                        list.Add(new MatchResult { Id=Str(row,"id"), Title=Str(row,"trackName"), Artist=Str(row,"artistName"), Duration=Duration(row,"duration",1000), Raw=Str(row,"syncedLyrics") });
                    break;
            }
            foreach (var item in list) item.Source = source;
            return list.Where(x=>!string.IsNullOrEmpty(x.Title)).ToList();
        }
        public static async Task<MatchResult> Load(MatchResult item) {
            try {
                if (item.Sheet != null) return item;
                string id = Escape(item.Id);
                string raw = item.Raw;
                object json;
                switch (item.Source) {
                    case "netease":
                        json = await Get("https://music.163.com/api/song/lyric?id=" + id + "&lv=-1&kv=-1&tv=-1", "https://music.163.com/").ConfigureAwait(false);
                        raw = Str(Field(json,"lrc"),"lyric");
                        break;
                    case "qq":
                        json = await Get("https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?format=json&nobase64=1&songmid=" + id, "https://y.qq.com/").ConfigureAwait(false);
                        raw = WebUtility.HtmlDecode(Str(json,"lyric"));
                        break;
                    case "kugou":
                        json = await Get("https://lyrics.kugou.com/download?ver=1&client=pc&fmt=lrc&charset=utf8&id=" + id + "&accesskey=" + Escape(item.Token)).ConfigureAwait(false);
                        raw = Encoding.UTF8.GetString(Convert.FromBase64String(Str(json,"content")));
                        break;
                }
                if (string.IsNullOrEmpty(raw) || raw.Length > 524288) return null;
                var sheet = LyricSheet.Parse(raw);
                if (!sheet.Lines.Any(l => !string.IsNullOrWhiteSpace(l.Text))) return null;
                item.Raw = raw;
                item.Sheet = sheet;
                return item;
            } catch (Exception) { return null; }
        }
        public static async Task<Lookup> Find(string source, string title, string artist, string album, long duration, bool manual) {
            var result = new Lookup();
            try {
                string query = (title + " " + artist).Trim();
                if (source == "lrclib" && !manual && duration > 0 && !string.IsNullOrEmpty(album)) {
                    try {
                        var exact = await Get("https://lrclib.net/api/get?track_name=" + Escape(title) + "&artist_name=" + Escape(artist)
                            + "&album_name=" + Escape(album) + "&duration=" + (long)Math.Round(duration / 1000.0)).ConfigureAwait(false);
                        if (exact != null) {
                            result.Best = await Load(new MatchResult { Source=source, Title=title, Artist=artist, Duration=duration, Raw=Str(exact,"syncedLyrics") }).ConfigureAwait(false);
                            if (result.Best != null) return result;
                            if (Str(exact,"instrumental") == "True") result.Status = "纯音乐";
                        }
                    } catch (Exception) { /* The search endpoint can still return a timed version. */ }
                }
                var found = await Search(source,query,duration).ConfigureAwait(false);
                result.Items = found.Take(8).ToArray();
                if (manual) return result;
                string normalizedTitle = Key(title);
                var matches = found.Where(m=>normalizedTitle.Length>0 && normalizedTitle==Key(m.Title) && SameArtist(artist,m.Artist)
                    && (duration <= 0 || (m.Duration > 0 && Math.Abs(m.Duration-duration)<=4000)))
                    .OrderBy(m=>Math.Abs(m.Duration-duration)).Take(2);
                foreach (var match in matches) {
                    result.Best = await Load(match).ConfigureAwait(false);
                    if (result.Best != null) return result;
                    result.Status = "未找到同步版本";
                }
                if (found.Count > 0 && result.Status == "未找到匹配歌词") result.Status = "有其他版本 · 手动查找";
            } catch (Exception) {
                result.Status = "暂时无法连接";
                result.Retry = true;
            }
            return result;
        }
    }
}
