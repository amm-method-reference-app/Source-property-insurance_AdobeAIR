package pi.core {
    /**
     * Money is an integer number of cents held in a Number (exact up to 2^53). Never use floating dollars.
     * Rounding is half-up. Basis points (bp) are 1/10000, permille is 1/1000.
     */
    public class Money {
        public static function round(x:Number):Number {
            return Math.floor(x + 0.5);
        }

        public static function mulPermille(cents:Number, permille:Number):Number {
            return Math.floor((cents * permille + 500) / 1000);
        }

        public static function mulBp(cents:Number, bp:Number):Number {
            return Math.floor((cents * bp + 5000) / 10000);
        }

        /** Splits total into n parts of equal size; the LAST part absorbs the remainder. 1000001 over 3 gives 333333, 333333, 333335. */
        public static function split(total:Number, n:int):Array {
            if (n < 1) {
                throw AppError.validation("Cannot split into fewer than one part.");
            }
            var base:Number = Math.floor(total / n);
            var parts:Array = [];
            var used:Number = 0;
            for (var i:int = 0; i < n - 1; i++) {
                parts.push(base);
                used += base;
            }
            parts.push(total - used);
            return parts;
        }

        /** 123456 -> "1,234.56" ; negatives as "-1,234.56". */
        public static function fmt(cents:Number):String {
            var neg:Boolean = cents < 0;
            var c:Number = Math.abs(Math.round(cents));
            var whole:Number = Math.floor(c / 100);
            var frac:Number = c - whole * 100;
            var ws:String = String(whole);
            var out:String = "";
            while (ws.length > 3) {
                out = "," + ws.substr(ws.length - 3) + out;
                ws = ws.substr(0, ws.length - 3);
            }
            out = ws + out;
            return (neg ? "-" : "") + out + "." + (frac < 10 ? "0" : "") + String(frac);
        }

        /** Plain decimal text "1234.56" without grouping (used in CSV). */
        public static function plain(cents:Number):String {
            return fmt(cents).split(",").join("");
        }

        /** Parses "1,234.5", "$12", "12.34" into cents without floating point. Returns NaN when not a valid amount. */
        public static function parse(text:String):Number {
            if (text == null) {
                return NaN;
            }
            var s:String = text.split("$").join("").split(",").join("");
            s = s.replace(/^\s+|\s+$/g, "");
            if (!/^-?\d+(\.\d{1,2})?$/.test(s)) {
                return NaN;
            }
            var neg:Boolean = s.charAt(0) == "-";
            if (neg) {
                s = s.substr(1);
            }
            var parts:Array = s.split(".");
            var whole:Number = parseInt(parts[0], 10);
            var fracText:String = parts.length > 1 ? String(parts[1]) : "";
            while (fracText.length < 2) {
                fracText += "0";
            }
            var cents:Number = whole * 100 + parseInt(fracText, 10);
            return neg ? -cents : cents;
        }

        /** True for a finite whole number of cents. */
        public static function isCents(x:Number):Boolean {
            return !isNaN(x) && isFinite(x) && Math.floor(x) == x;
        }
    }
}
