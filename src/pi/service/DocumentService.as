package pi.service {
    import flash.filesystem.File;
    import flash.filesystem.FileMode;
    import flash.filesystem.FileStream;
    import flash.utils.ByteArray;

    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Config;
    import pi.core.DateUtil;
    import pi.core.Log;
    import pi.core.Ref;
    import pi.core.Validate;
    import pi.db.Database;
    import pi.security.Context;
    import pi.security.Permission;
    import pi.security.Sha256;

    /**
     * Document metadata lives in the document table; the bytes live in a folder the caller passes in (the application
     * storage folder in the app, a temp folder in tests). The stored file name is generated here (DOC-000001.pdf) and
     * is never derived from user text, so a hostile file name cannot reach the file system. The recorded SHA-256 is
     * re-checked on every read, so a file edited outside the application is reported instead of silently served.
     */
    public class DocumentService {
        private static const OWNERS:Object = {Customer: "customer", Policy: "policy", Claim: "claim"};
        private static const MIME:Object = {pdf: "application/pdf", txt: "text/plain", csv: "text/csv", png: "image/png", jpg: "image/jpeg"};
        private static const COUNTER:String = "DOC";

        public static function list(ctx:Context, ownerType:String, ownerId:Number):Array {
            ctx.require(Permission.DOCUMENT_READ);
            ownerTable(ownerType);
            Validate.id(ownerId, "Owner id");
            return ctx.db.query("SELECT id, owner_type, owner_id, filename, stored_name, size_bytes, mime, sha256, uploaded_by, uploaded_at, note " +
                "FROM document WHERE owner_type = :t AND owner_id = :id ORDER BY id DESC", {t: ownerType, id: ownerId});
        }

        public static function storeBytes(ctx:Context, ownerType:String, ownerId:Number, filename:String, bytes:ByteArray,
                                          dir:File, note:String):Number {
            ctx.require(Permission.DOCUMENT_WRITE);
            var db:Database = ctx.db;
            var table:String = ownerTable(ownerType);
            Validate.id(ownerId, "Owner id");
            var display:String = displayName(filename);
            var ext:String = extensionOf(display);
            if (bytes == null || bytes.length == 0) {
                throw AppError.validation("The file is empty.");
            }
            var maxKb:int = Config.getInt(db, Config.MAX_DOC_KB);
            if (bytes.length > maxKb * 1024) {
                throw new AppError("The file is larger than the limit of " + maxKb + " KB.", AppError.LIMIT);
            }
            if (dir == null) {
                throw AppError.validation("The document folder is not set.");
            }
            var cleanNote:String = note == null ? "" : Validate.trim(note);
            Validate.maxLen(cleanNote, 300, "Note");
            if (int(db.scalar("SELECT COUNT(*) FROM " + table + " WHERE id = :id", {id: ownerId})) == 0) {
                throw AppError.notFound(ownerType);
            }
            var hash:String = Sha256.toHex(Sha256.digest(bytes));
            var written:File = null;
            var id:Number = 0;
            try {
                db.tx(function():void {
                    var storedName:String = Ref.format(COUNTER, Ref.nextNumber(db, COUNTER)) + "." + ext;
                    if (!dir.exists) {
                        dir.createDirectory();
                    }
                    var target:File = dir.resolvePath(storedName);
                    if (target.exists) {
                        throw new AppError("A stored file with the generated name already exists. Nothing was changed.", AppError.CONFLICT);
                    }
                    writeFile(target, bytes);
                    written = target;
                    id = db.insert("INSERT INTO document (owner_type, owner_id, filename, stored_name, size_bytes, mime, sha256, uploaded_by, uploaded_at, note) " +
                        "VALUES (:t, :oid, :fn, :sn, :size, :mime, :sha, :by, :at, :note)",
                        {t: ownerType, oid: ownerId, fn: display, sn: storedName, size: bytes.length, mime: MIME[ext], sha: hash,
                            by: ctx.username, at: DateUtil.stamp(), note: cleanNote == "" ? null : cleanNote});
                    ctx.audit("document", id, "document.store", Audit.OK, ownerType + " " + ownerId + ", " + bytes.length + " bytes");
                });
            } catch (e:Error) {
                // the row is rolled back by tx(); the file written before the failure must not outlive it
                if (written != null && written.exists) {
                    try {
                        written.deleteFile();
                    } catch (cleanup:Error) {
                        Log.error(db, "DocumentService.storeBytes", "Orphan file " + written.name + " could not be deleted: " + cleanup.message);
                    }
                }
                if (e is AppError) {
                    throw e;
                }
                Log.error(db, "DocumentService.storeBytes", e.message);
                throw new AppError("The document could not be stored. Check the folder and its permissions.", AppError.DB);
            }
            return id;
        }

        public static function upload(ctx:Context, ownerType:String, ownerId:Number, source:File, dir:File, note:String):Number {
            ctx.require(Permission.DOCUMENT_WRITE);
            if (source == null || !source.exists || source.isDirectory) {
                throw AppError.validation("Choose an existing file to upload.");
            }
            var maxKb:int = Config.getInt(ctx.db, Config.MAX_DOC_KB);
            if (source.size > maxKb * 1024) {
                throw new AppError("The file is larger than the limit of " + maxKb + " KB.", AppError.LIMIT);
            }
            var bytes:ByteArray = readFile(source, ctx.db);
            return storeBytes(ctx, ownerType, ownerId, source.name, bytes, dir, note);
        }

        /** Returns the stored bytes after re-checking the checksum. A mismatch is audited as FAILED and thrown as CONFLICT. */
        public static function readBytes(ctx:Context, id:Number, dir:File):ByteArray {
            ctx.require(Permission.DOCUMENT_READ);
            var row:Object = loadRow(ctx.db, id);
            var file:File = storedFile(row, dir);
            if (!file.exists) {
                throw new AppError("The stored file for this document is missing.", AppError.NOT_FOUND);
            }
            var bytes:ByteArray = readFile(file, ctx.db);
            if (Sha256.toHex(Sha256.digest(bytes)) != String(row.sha256)) {
                ctx.audit("document", id, "document.read", Audit.FAILED, "checksum mismatch");
                throw new AppError("The stored file no longer matches its recorded checksum and was not opened.", AppError.CONFLICT);
            }
            bytes.position = 0;
            ctx.audit("document", id, "document.read", Audit.OK, null);
            return bytes;
        }

        public static function remove(ctx:Context, id:Number, dir:File):void {
            ctx.require(Permission.DOCUMENT_WRITE);
            var row:Object = loadRow(ctx.db, id);
            var file:File = storedFile(row, dir);
            ctx.db.tx(function():void {
                ctx.db.exec("DELETE FROM document WHERE id = :id", {id: id});
                ctx.audit("document", id, "document.remove", Audit.OK, String(row.filename));
                // last step: if the file cannot be deleted the whole removal rolls back and the row stays
                if (file.exists) {
                    file.deleteFile();
                }
            });
        }

        // ---------------------------------------------------------------- helpers

        private static function ownerTable(ownerType:String):String {
            if (ownerType == null || !OWNERS.hasOwnProperty(ownerType)) {
                throw AppError.validation("Owner type must be one of: Customer, Policy, Claim.");
            }
            return String(OWNERS[ownerType]);
        }

        /** Strips any path, drops control characters and refuses ".." so a name can never point outside a folder. */
        private static function displayName(raw:String):String {
            var s:String = raw == null ? "" : raw;
            if (s.indexOf("..") >= 0) {
                throw AppError.validation("The file name is not allowed.");
            }
            s = s.split("\\").join("/");
            s = s.substr(s.lastIndexOf("/") + 1);
            s = Validate.trim(s.replace(/[\x00-\x1F\x7F]/g, ""));
            if (s.length == 0) {
                throw AppError.validation("The file name is required.");
            }
            Validate.maxLen(s, 100, "File name");
            return s;
        }

        private static function extensionOf(name:String):String {
            var dot:int = name.lastIndexOf(".");
            var ext:String = (dot < 1 || dot == name.length - 1) ? "" : name.substr(dot + 1).toLowerCase();
            if (!MIME.hasOwnProperty(ext)) {
                throw AppError.validation("Only pdf, txt, csv, png and jpg files are accepted.");
            }
            return ext;
        }

        private static function loadRow(db:Database, id:Number):Object {
            Validate.id(id, "Document id");
            var row:Object = db.one("SELECT * FROM document WHERE id = :id", {id: id});
            if (row == null) {
                throw AppError.notFound("Document");
            }
            return row;
        }

        /** The stored name comes from the database, so it is checked against the generated pattern before it touches a path. */
        private static function storedFile(row:Object, dir:File):File {
            if (dir == null) {
                throw AppError.validation("The document folder is not set.");
            }
            var name:String = String(row.stored_name);
            if (!/^DOC-\d+\.(pdf|txt|csv|png|jpg)$/.test(name)) {
                throw AppError.state("The stored file name of this document is not valid.");
            }
            return dir.resolvePath(name);
        }

        private static function writeFile(f:File, bytes:ByteArray):void {
            var fs:FileStream = new FileStream();
            try {
                fs.open(f, FileMode.WRITE);
                fs.writeBytes(bytes, 0, bytes.length);
            } finally {
                fs.close();
            }
        }

        private static function readFile(f:File, db:Database):ByteArray {
            var bytes:ByteArray = new ByteArray();
            var fs:FileStream = new FileStream();
            try {
                fs.open(f, FileMode.READ);
                fs.readBytes(bytes, 0, int(f.size));
            } catch (e:Error) {
                Log.error(db, "DocumentService.readFile", e.message);
                throw AppError.validation("The file could not be read.");
            } finally {
                fs.close();
            }
            bytes.position = 0;
            return bytes;
        }
    }
}
