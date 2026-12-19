using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.Text;
using System.Web.Script.Serialization;

namespace MicsLegacy
{
    /// <summary>Small helpers over JavaScriptSerializer's untyped graph
    /// (Dictionary&lt;string,object&gt; / ArrayList / string / bool / int / double).
    /// The engine's answers are rendered generically, so the UI never invents
    /// a shape the dispatcher did not send.</summary>
    internal static class J
    {
        private static readonly JavaScriptSerializer Ser = Create();

        private static JavaScriptSerializer Create()
        {
            var s = new JavaScriptSerializer();
            s.MaxJsonLength = int.MaxValue;
            s.RecursionLimit = 200;
            return s;
        }

        public static string Stringify(object value)
        {
            return Ser.Serialize(value);
        }

        public static object Parse(string text)
        {
            return Ser.DeserializeObject(text);
        }

        public static Dictionary<string, object> Dict(object value)
        {
            return value as Dictionary<string, object>;
        }

        public static ArrayList Arr(object value)
        {
            var list = value as ArrayList;
            if (list != null) return list;
            var arr = value as object[];
            if (arr != null) return new ArrayList(arr);
            return null;
        }

        public static object Get(object value, string key)
        {
            var d = Dict(value);
            if (d == null) return null;
            object v;
            return d.TryGetValue(key, out v) ? v : null;
        }

        public static string Str(object value, string key)
        {
            var v = Get(value, key);
            return v == null ? "" : Convert.ToString(v, CultureInfo.InvariantCulture);
        }

        public static string Text(object value)
        {
            if (value == null) return "";
            if (value is bool) return ((bool)value) ? "true" : "false";
            if (value is IDictionary || value is IEnumerable && !(value is string))
                return Stringify(value);
            return Convert.ToString(value, CultureInfo.InvariantCulture);
        }

        public static bool Bool(object value, string key, bool fallback)
        {
            var v = Get(value, key);
            if (v is bool) return (bool)v;
            if (v == null) return fallback;
            bool b;
            return bool.TryParse(Convert.ToString(v), out b) ? b : fallback;
        }

        public static long Long(object value, string key, long fallback)
        {
            var v = Get(value, key);
            if (v == null) return fallback;
            try { return Convert.ToInt64(v, CultureInfo.InvariantCulture); }
            catch { return fallback; }
        }

        public static Dictionary<string, object> Obj(params object[] pairs)
        {
            var d = new Dictionary<string, object>();
            for (int i = 0; i + 1 < pairs.Length; i += 2)
            {
                if (pairs[i + 1] != null) d[Convert.ToString(pairs[i])] = pairs[i + 1];
            }
            return d;
        }

        /// <summary>Human-readable rendering for the detail pane.</summary>
        public static string Pretty(object value)
        {
            var sb = new StringBuilder();
            Write(sb, value, 0);
            return sb.ToString();
        }

        private static void Write(StringBuilder sb, object value, int depth)
        {
            string pad = new string(' ', depth * 2);
            var d = Dict(value);
            if (d != null)
            {
                if (d.Count == 0) { sb.Append("{}"); return; }
                sb.Append("{\n");
                bool first = true;
                foreach (var kv in d)
                {
                    if (!first) sb.Append(",\n");
                    first = false;
                    sb.Append(pad).Append("  ").Append(kv.Key).Append(": ");
                    Write(sb, kv.Value, depth + 1);
                }
                sb.Append("\n").Append(pad).Append("}");
                return;
            }
            var a = Arr(value);
            if (a != null)
            {
                if (a.Count == 0) { sb.Append("[]"); return; }
                sb.Append("[\n");
                for (int i = 0; i < a.Count; i++)
                {
                    if (i > 0) sb.Append(",\n");
                    sb.Append(pad).Append("  ");
                    Write(sb, a[i], depth + 1);
                }
                sb.Append("\n").Append(pad).Append("]");
                return;
            }
            sb.Append(Text(value));
        }
    }
}
