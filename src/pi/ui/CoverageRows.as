package pi.ui {
    import pi.app.UiUtil;
    import pi.core.Const;
    import pi.core.Money;

    /**
     * Grid rows for the coverage editor. The DataGrid edits plain strings (limitText, dedText); they are parsed to cents only
     * when an action runs, through UiUtil.parseMoney. A blank limit means "coverage not selected" and is left out.
     * Row shape: {code, limitText, dedText, premium_cents}.
     */
    public class CoverageRows {
        /** One row per coverage code, filled from existing policy coverage rows (limit_cents, deductible_cents, premium_cents). */
        public static function merge(existing:Array):Array {
            var out:Array = [];
            for (var i:int = 0; i < Const.COVERAGE_CODES.length; i++) {
                var code:String = String(Const.COVERAGE_CODES[i]);
                var row:Object = {code: code, limitText: "", dedText: "", premium_cents: null};
                for (var j:int = 0; existing != null && j < existing.length; j++) {
                    if (String(existing[j].code) == code) {
                        row.limitText = Money.fmt(Number(existing[j].limit_cents));
                        row.dedText = Money.fmt(Number(existing[j].deductible_cents));
                        row.premium_cents = Number(existing[j].premium_cents);
                    }
                }
                out.push(row);
            }
            return out;
        }

        /** Starting rows for a new quote: the dwelling limit is prefilled with the replacement cost, everything else is blank. */
        public static function forProperty(property:Object):Array {
            var rows:Array = merge(null);
            rows[0].limitText = Money.fmt(Number(property.replacement_cents));
            rows[0].dedText = Money.fmt(100000);
            return rows;
        }

        /** Service form: [{code, limitCents, deductibleCents}] for every row that has a limit. Throws a validation error on bad text. */
        public static function toCoverages(rows:Array):Array {
            var out:Array = [];
            for (var i:int = 0; i < rows.length; i++) {
                var lim:String = UiUtil.str(rows[i], "limitText").replace(/^\s+|\s+$/g, "");
                if (lim.length == 0) {
                    continue;
                }
                var ded:String = UiUtil.str(rows[i], "dedText").replace(/^\s+|\s+$/g, "");
                out.push({
                    code: rows[i].code,
                    limitCents: UiUtil.parseMoney(lim, rows[i].code + " limit"),
                    deductibleCents: ded.length == 0 ? 0 : UiUtil.parseMoney(ded, rows[i].code + " deductible")
                });
            }
            return out;
        }

        /** Copies the per-coverage premiums of a RatingService.worksheet result into the rows; returns the same rows. */
        public static function applyWorksheet(rows:Array, ws:Object):Array {
            for (var i:int = 0; i < rows.length; i++) {
                rows[i].premium_cents = null;
                for (var j:int = 0; j < ws.coverages.length; j++) {
                    if (String(ws.coverages[j].code) == String(rows[i].code)) {
                        rows[i].premium_cents = Number(ws.coverages[j].premiumCents);
                    }
                }
            }
            return rows;
        }
    }
}
