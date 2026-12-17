package pi.core {
    /**
     * The one error type services throw for expected failures. `code` is one of:
     * VALIDATION, DENIED, SESSION, NOT_FOUND, CONFLICT, STATE, LIMIT, DB, LOCKED.
     * Messages are shown to users, so they must never contain passwords, hashes or SQL parameters.
     */
    public class AppError extends Error {
        public static const VALIDATION:String = "VALIDATION";
        public static const DENIED:String = "DENIED";
        public static const SESSION:String = "SESSION";
        public static const NOT_FOUND:String = "NOT_FOUND";
        public static const CONFLICT:String = "CONFLICT";
        public static const STATE:String = "STATE";
        public static const LIMIT:String = "LIMIT";
        public static const DB:String = "DB";
        public static const LOCKED:String = "LOCKED";

        public var code:String;

        public function AppError(message:String, code:String = "VALIDATION") {
            super(message);
            this.code = code;
            this.name = "AppError";
        }

        public static function validation(message:String):AppError {
            return new AppError(message, VALIDATION);
        }

        public static function notFound(what:String):AppError {
            return new AppError(what + " was not found.", NOT_FOUND);
        }

        public static function state(message:String):AppError {
            return new AppError(message, STATE);
        }
    }
}
