package pi.app {
    import mx.controls.Alert;
    import mx.controls.dataGridClasses.DataGridColumn;
    import mx.events.CloseEvent;

    import pi.core.AppError;
    import pi.core.Log;
    import pi.core.Money;

    /** Helpers shared by every MXML view. Views never show raw Error text from unexpected failures. */
    public class UiUtil {
        private static var _busy:Object = {};

        /** The text a user may see for an error. Unexpected errors get a generic message; details go to the error log. */
        public static function messageFor(e:Error, model:AppModel = null):String {
            if (e is AppError) {
                return e.message;
            }
            if (model != null && model.isConnected) {
                Log.error(model.db, "ui", e.name + ": " + e.message);
            }
            return "Something unexpected went wrong. The details were written to the error log.";
        }

        public static function showError(e:Error, model:AppModel = null):void {
            Alert.show(messageFor(e, model), "Cannot complete that action", Alert.OK);
        }

        public static function info(text:String, title:String = "Done"):void {
            Alert.show(text, title, Alert.OK);
        }

        public static function confirm(text:String, onYes:Function, title:String = "Please confirm"):void {
            Alert.show(text, title, Alert.YES | Alert.NO, null, function(ev:CloseEvent):void {
                if (ev.detail == Alert.YES) {
                    onYes();
                }
            }, null, Alert.NO);
        }

        /**
         * Runs fn unless an action with the same key is already running (duplicate-submit guard for double clicks).
         * Errors are shown to the user; the key is always released. Returns true when fn ran without error.
         */
        public static function guarded(key:String, fn:Function, model:AppModel = null):Boolean {
            if (_busy[key] === true) {
                return false;
            }
            _busy[key] = true;
            try {
                fn();
                return true;
            } catch (e:Error) {
                showError(e, model);
                return false;
            } finally {
                delete _busy[key];
            }
        }

        public static function isBusy(key:String):Boolean {
            return _busy[key] === true;
        }

        /** DataGridColumn.labelFunction factory for a cents field. */
        public static function moneyLabel(field:String):Function {
            return function(item:Object, column:DataGridColumn):String {
                return item[field] == null ? "" : Money.fmt(Number(item[field]));
            };
        }

        /** Parses a money text box. Throws a user-safe validation error for bad input. */
        public static function parseMoney(text:String, label:String):Number {
            var n:Number = Money.parse(text);
            if (isNaN(n)) {
                throw AppError.validation(label + " is not a valid amount (use digits with an optional .00).");
            }
            return n;
        }

        /** Null-safe string for a row field. */
        public static function str(row:Object, field:String):String {
            return (row == null || row[field] == null) ? "" : String(row[field]);
        }
    }
}
