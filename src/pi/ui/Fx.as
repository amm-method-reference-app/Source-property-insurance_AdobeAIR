package pi.ui {
    import flash.display.DisplayObject;

    import mx.controls.Button;
    import mx.controls.ComboBox;
    import mx.controls.DateField;
    import mx.controls.Label;
    import mx.controls.dataGridClasses.DataGridColumn;
    import mx.core.Application;
    import mx.core.IFlexDisplayObject;
    import mx.core.UIComponent;
    import mx.managers.PopUpManager;

    import pi.app.AppModel;
    import pi.app.UiUtil;
    import pi.core.DateUtil;
    import pi.core.Money;

    /**
     * View helpers shared by the MXML files: running a service action with the button disabled, building input dialogs,
     * and converting between Flex controls and the text forms the services expect (ISO dates, plain strings).
     * Unverified Flex calls used here: PopUpManager.createPopUp/removePopUp, Application.application,
     * systemManager.popUpChildren, DateField.selectedDate, ComboBox.dataProvider.getItemAt.
     */
    public class Fx {
        /** First entry of a filter ComboBox; sel() turns it into "" which the search services read as "no filter". */
        public static const ANY:String = "(any)";

        public static function withAny(values:Array):Array {
            return [ANY].concat(values);
        }

        /** The chosen text of a ComboBox of strings; "" when nothing or ANY is chosen. */
        public static function sel(cb:ComboBox):String {
            return (cb.selectedItem == null || cb.selectedItem == ANY) ? "" : String(cb.selectedItem);
        }

        public static function select(cb:ComboBox, value:String):void {
            var dp:Object = cb.dataProvider;
            for (var i:int = 0; i < dp.length; i++) {
                if (String(dp.getItemAt(i)) == value) {
                    cb.selectedIndex = i;
                    return;
                }
            }
            cb.selectedIndex = -1;
        }

        /**
         * DateField.selectedDate is local midnight, while DateUtil.format reads UTC parts. Rebuilding the date from the
         * local parts as UTC avoids a one-day shift on workstations east of UTC.
         */
        public static function dateText(df:DateField):String {
            var d:Date = df.selectedDate;
            if (d == null) {
                return "";
            }
            return DateUtil.format(new Date(Date.UTC(d.getFullYear(), d.getMonth(), d.getDate())));
        }

        public static function setDate(df:DateField, iso:String):void {
            var p:Date = DateUtil.parse(iso);
            df.selectedDate = (p == null) ? null : new Date(p.getUTCFullYear(), p.getUTCMonth(), p.getUTCDate());
        }

        /** Index of the row whose id equals the given id, or -1. */
        public static function indexOfId(rows:Array, id:Number):int {
            for (var i:int = 0; i < rows.length; i++) {
                if (Number(rows[i].id) == id) {
                    return i;
                }
            }
            return -1;
        }

        /** Number from a text box; NaN when blank or not numeric, so the service's range check produces the message (Number("") would be 0). */
        public static function num(text:String):Number {
            var t:String = (text == null) ? "" : text.replace(/^\s+|\s+$/g, "");
            return t.length == 0 ? NaN : Number(t);
        }

        /** Shows or hides a control without leaving a gap in the layout. */
        public static function show(c:UIComponent, visible:Boolean):void {
            c.visible = visible;
            c.includeInLayout = visible;
        }

        /** Shows the "No records found." label when a result set is empty. */
        public static function showEmpty(lbl:Label, count:int):void {
            show(lbl, count == 0);
        }

        /** Customer display name from a customer row or a joined row (customer_name, org_name or first/last name). */
        public static function custName(row:Object):String {
            if (row == null) {
                return "";
            }
            if (row.customer_name != null) {
                return String(row.customer_name);
            }
            var org:String = UiUtil.str(row, "org_name");
            if (org.length > 0) {
                return org;
            }
            var person:String = (UiUtil.str(row, "first_name") + " " + UiUtil.str(row, "last_name")).replace(/^\s+|\s+$/g, "");
            if (person.length == 0 && row.customer_id != null) {
                return "Customer #" + String(row.customer_id);
            }
            return person;
        }

        // DataGridColumn label functions: the column's dataField names the row field, so one function serves every column.
        public static function custCol(item:Object, col:DataGridColumn):String {
            return custName(item);
        }

        /** Policy number when the row carries one, otherwise the id (claim rows may or may not be joined to the policy). */
        public static function policyCol(item:Object, col:DataGridColumn):String {
            if (item.policy_no != null) {
                return String(item.policy_no);
            }
            return item.policy_id == null ? "" : "#" + String(item.policy_id);
        }

        public static function moneyCol(item:Object, col:DataGridColumn):String {
            return item[col.dataField] == null ? "" : Money.fmt(Number(item[col.dataField]));
        }

        public static function yesNoCol(item:Object, col:DataGridColumn):String {
            return int(item[col.dataField]) == 1 ? "Yes" : "No";
        }

        public static function permilleCol(item:Object, col:DataGridColumn):String {
            return item[col.dataField] == null ? "" : (Number(item[col.dataField]) / 1000).toFixed(3);
        }

        /**
         * Runs a service action: optional confirmation first, the button is disabled while it runs, errors are shown by
         * UiUtil.guarded, and `after` (usually the view's button-state function) runs last so the button state is re-derived.
         */
        public static function act(key:String, btn:Button, fn:Function, model:AppModel, after:Function = null, confirmText:String = null):void {
            var go:Function = function():void {
                if (btn != null) {
                    btn.enabled = false;
                }
                try {
                    UiUtil.guarded(key, fn, model);
                } finally {
                    if (btn != null) {
                        btn.enabled = true;
                    }
                    if (after != null) {
                        after();
                    }
                }
            };
            if (confirmText == null) {
                go();
            } else {
                UiUtil.confirm(confirmText, go);
            }
        }

        /** Field spec for ask(). kind: text, area, money, date, combo, check. `options` (Array of String) is required for combo. */
        public static function field(key:String, label:String, kind:String = "text", value:* = "", options:Array = null):Object {
            return {key: key, label: label, kind: kind, value: value, options: options};
        }

        /**
         * Opens a modal input dialog. onOk(values:Object) runs inside UiUtil.guarded: a thrown error keeps the dialog open
         * (the error is shown), returning exactly false keeps it open silently, anything else closes it.
         * Values: text/area/money give String, date gives "yyyy-MM-dd" or "", combo gives String, check gives Boolean.
         */
        public static function ask(title:String, fields:Array, onOk:Function, model:AppModel, key:String):FieldDialog {
            var dlg:FieldDialog = PopUpManager.createPopUp(Application.application as DisplayObject, FieldDialog, true) as FieldDialog;
            dlg.setup(title, fields, onOk, model, key);
            return dlg;
        }

        /** Removes every open pop-up (dialogs, alerts) when the user is signed out so nothing stays usable. */
        public static function closePopups():void {
            try {
                var pc:Object = Application.application.systemManager.popUpChildren;
                var open:Array = [];
                for (var i:int = 0; i < pc.numChildren; i++) {
                    open.push(pc.getChildAt(i));
                }
                for (var j:int = 0; j < open.length; j++) {
                    try {
                        PopUpManager.removePopUp(open[j] as IFlexDisplayObject);
                    } catch (inner:Error) {
                        // modal-blocker sprites are not pop-ups; they go away with their dialog
                    }
                }
            } catch (e:Error) {
                // best effort only: the session is already closed, so a leftover dialog cannot reach any service
            }
        }
    }
}
