package pi.core {
    /**
     * CSV output. Text cells that start with = + - @ tab or CR are prefixed with an apostrophe so spreadsheets do not
     * run them as formulas. Numbers (typeof number) are written as plain numbers and are not altered.
     */
    public class Csv {
        public static function field(v:*):String {
            if (v == null) {
                return "";
            }
            var s:String;
            if (v is Number) {
                s = String(v);
            } else {
                s = String(v);
                if (s.length > 0 && "=+-@\t\r".indexOf(s.charAt(0)) >= 0) {
                    s = "'" + s;
                }
            }
            if (s.indexOf(",") >= 0 || s.indexOf("\"") >= 0 || s.indexOf("\n") >= 0 || s.indexOf("\r") >= 0) {
                s = "\"" + s.split("\"").join("\"\"") + "\"";
            }
            return s;
        }

        public static function row(cells:Array):String {
            var out:Array = [];
            for (var i:int = 0; i < cells.length; i++) {
                out.push(field(cells[i]));
            }
            return out.join(",");
        }

        /** headers: Array of column names; rows: Array of Arrays. Lines end with CRLF. */
        public static function table(headers:Array, rows:Array):String {
            var lines:Array = [row(headers)];
            for (var i:int = 0; i < rows.length; i++) {
                lines.push(row(rows[i] as Array));
            }
            return lines.join("\r\n") + "\r\n";
        }
    }
}
