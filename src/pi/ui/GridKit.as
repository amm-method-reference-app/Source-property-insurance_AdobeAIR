package pi.ui {
    import mx.controls.DataGrid;
    import mx.controls.Label;
    import mx.controls.dataGridClasses.DataGridColumn;
    import mx.core.UIComponent;

    import pi.app.UiUtil;
    import pi.core.AppError;
    import pi.core.Money;

    /**
     * Small display helpers for the Slice F views (no business rules): id parsing, empty-state label, grids whose
     * columns are not known at compile time, and text for service results whose field names the contract leaves open.
     * Unverified Flex calls: DataGrid.columns assignment, DataGridColumn.labelFunction/sortable, Label.includeInLayout.
     */
    public class GridKit {
        /** Whole-number id from a text box. Blank gives 0 when not required. */
        public static function id(text:String, label:String, required:Boolean = true):Number {
            var t:String = text.replace(/^\s+|\s+$/g, "");
            if (t.length == 0) {
                if (required) {
                    throw AppError.validation(label + " is required.");
                }
                return 0;
            }
            if (!/^\d{1,9}$/.test(t)) {
                throw AppError.validation(label + " must be a whole number.");
            }
            return Number(t);
        }

        /** Shows the "No records found." label only when there are no rows. */
        public static function showEmpty(lbl:Label, count:int):void {
            lbl.visible = (count == 0);
            lbl.includeInLayout = (count == 0);
        }

        /** Shows or hides a control and removes it from the layout when hidden (role-based visibility). */
        public static function show(c:UIComponent, on:Boolean):void {
            c.visible = on;
            c.includeInLayout = on;
        }

        public static function isCentsKey(key:String):Boolean {
            return /(_cents|Cents)$/.test(key);
        }

        /** Readable text for any service value: arrays and objects are flattened, cents fields use Money.fmt. */
        public static function describe(v:*, key:String = ""):String {
            if (v == null) {
                return "";
            }
            if (v is Array) {
                var parts:Array = [];
                for (var i:int = 0; i < v.length; i++) {
                    parts.push(describe(v[i]));
                }
                return parts.join("; ");
            }
            if (typeof(v) == "object") {
                var items:Array = [];
                for (var k:String in v) {
                    items.push(k + "=" + describe(v[k], k));
                }
                return items.join(", ");
            }
            if (key.length > 0 && isCentsKey(key) && !isNaN(Number(v))) {
                return Money.fmt(Number(v));
            }
            return String(v);
        }

        /** One "key: value" line per top-level key of a result object (field order is not guaranteed). */
        public static function lines(obj:Object):String {
            var out:Array = [];
            for (var k:String in obj) {
                out.push(k + ": " + describe(obj[k], k));
            }
            return out.join("\n");
        }

        /** Columns taken from the keys of the first row (used where the contract does not fix the row shape). */
        public static function autoColumns(grid:DataGrid, rows:Array):void {
            var cols:Array = [];
            if (rows.length > 0) {
                for (var k:String in rows[0]) {
                    var c:DataGridColumn = new DataGridColumn(k);
                    c.headerText = k;
                    if (isCentsKey(k)) {
                        c.labelFunction = UiUtil.moneyLabel(k);
                        c.setStyle("textAlign", "right");
                    }
                    cols.push(c);
                }
            }
            grid.columns = cols;
        }

        /** Report rows are arrays; each is wrapped so the DataGrid item is an Object {r: rowArray}. */
        public static function wrapRows(rows:Array):Array {
            var out:Array = [];
            for (var i:int = 0; i < rows.length; i++) {
                out.push({r: rows[i]});
            }
            return out;
        }

        /** Column showing element `index` of the wrapped row array. `index` is a parameter, so each closure keeps its own value. */
        public static function indexColumn(index:int, header:String):DataGridColumn {
            var c:DataGridColumn = new DataGridColumn();
            c.headerText = header;
            c.sortable = false;
            c.labelFunction = function(item:Object, column:DataGridColumn):String {
                var v:* = item.r[index];
                return v == null ? "" : String(v);
            };
            return c;
        }

        public static function reportColumns(grid:DataGrid, headers:Array):void {
            var cols:Array = [];
            for (var i:int = 0; i < headers.length; i++) {
                cols.push(indexColumn(i, String(headers[i])));
            }
            grid.columns = cols;
        }

        /** labelFunction for a cents column: reads the column's dataField. */
        public static function centsCol(item:Object, col:DataGridColumn):String {
            return item[col.dataField] == null ? "" : Money.fmt(Number(item[col.dataField]));
        }

        /** labelFunction for a 0/1 column: reads the column's dataField. */
        public static function yesNoCol(item:Object, col:DataGridColumn):String {
            return int(item[col.dataField]) == 1 ? "Yes" : "No";
        }

        /** Cents text for a cell: "" when null. */
        public static function cents(v:*):String {
            return v == null ? "" : Money.fmt(Number(v));
        }
    }
}
