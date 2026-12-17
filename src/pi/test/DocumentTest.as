package pi.test {
    import flash.filesystem.File;
    import flash.filesystem.FileMode;
    import flash.filesystem.FileStream;
    import flash.utils.ByteArray;

    import pi.core.AppError;
    import pi.core.Config;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.DocumentService;
    import pi.service.TemplateService;

    /**
     * DocumentService and TemplateService. Files go to a temporary folder created per test with File.createTempDirectory()
     * (AIR 2.0). Status: Not run.
     */
    public class DocumentTest extends TestCase {
        private static const HELLO_SHA256:String = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824";

        private var db:Database;
        private var csr:Context;
        private var dir:File;
        private var owner:Number;

        override public function setUp():void {
            db = TestSupport.newDb();
            csr = TestSupport.ctxFor(db, Const.ROLE_CSR);
            dir = File.createTempDirectory();
            owner = ClaimFixture.customer(db);
        }

        override public function tearDown():void {
            db.close();
            try {
                dir.deleteDirectory(true);
            } catch (e:Error) {
            }
        }

        private function bytesOf(text:String):ByteArray {
            var b:ByteArray = new ByteArray();
            b.writeUTFBytes(text);
            return b;
        }

        private function filler(n:int):ByteArray {
            var b:ByteArray = new ByteArray();
            for (var i:int = 0; i < n; i++) {
                b.writeByte(65);
            }
            return b;
        }

        private function store(name:String = "note.txt", text:String = "hello"):Number {
            return DocumentService.storeBytes(csr, Const.OWNER_CUSTOMER, owner, name, bytesOf(text), dir, "");
        }

        override public function register():void {
            add("storeBytes records name, size, mime and the SHA-256 of 'hello', and readBytes returns the bytes", function():void {
                var id:Number = store();
                var row:Object = db.one("SELECT * FROM document WHERE id = :id", {id: id});
                assertEquals("note.txt", String(row.filename));
                assertEquals("DOC-000001.txt", String(row.stored_name), "generated, not taken from the user");
                assertEquals(5, int(row.size_bytes));
                assertEquals("text/plain", String(row.mime));
                assertEquals(HELLO_SHA256, String(row.sha256));
                assertTrue(dir.resolvePath("DOC-000001.txt").exists, "file written to the folder");
                assertEquals("hello", DocumentService.readBytes(csr, id, dir).readUTFBytes(5));
                assertEquals(1, TestSupport.auditCount(db, "document.store", "OK"));
                assertEquals(1, DocumentService.list(csr, Const.OWNER_CUSTOMER, owner).length);
            });

            add("a path in the file name is stripped and the stored name ignores it", function():void {
                var id:Number = store("C:\\temp\\Report.PDF");
                var row:Object = db.one("SELECT filename, stored_name, mime FROM document WHERE id = :id", {id: id});
                assertEquals("Report.PDF", String(row.filename));
                assertEquals("DOC-000001.pdf", String(row.stored_name));
                assertEquals("application/pdf", String(row.mime));
            });

            add("refuses '..', unknown extensions, a missing extension and empty content", function():void {
                assertThrows(function():void { store("../evil.txt"); }, AppError.VALIDATION);
                assertThrows(function():void { store("run.exe"); }, AppError.VALIDATION);
                assertThrows(function():void { store("noextension"); }, AppError.VALIDATION);
                assertThrows(function():void { store("empty.txt", ""); }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "document"));
            });

            add("size limit: exactly MAX_DOC_KB is stored, one byte more is refused with LIMIT", function():void {
                Config.set(db, Config.MAX_DOC_KB, "1");
                DocumentService.storeBytes(csr, Const.OWNER_CUSTOMER, owner, "a.txt", filler(1024), dir, "");
                assertThrows(function():void {
                    DocumentService.storeBytes(csr, Const.OWNER_CUSTOMER, owner, "b.txt", filler(1025), dir, "");
                }, AppError.LIMIT);
                assertEquals(1, TestSupport.count(db, "document"));
            });

            add("unknown owner, bad owner type and a role without document.write are refused", function():void {
                assertThrows(function():void {
                    DocumentService.storeBytes(csr, Const.OWNER_CUSTOMER, owner + 99, "a.txt", bytesOf("x"), dir, "");
                }, AppError.NOT_FOUND);
                assertThrows(function():void {
                    DocumentService.storeBytes(csr, "Invoice", owner, "a.txt", bytesOf("x"), dir, "");
                }, AppError.VALIDATION);
                var ro:Context = TestSupport.ctxFor(db, Const.ROLE_READONLY);
                assertThrows(function():void {
                    DocumentService.storeBytes(ro, Const.OWNER_CUSTOMER, owner, "a.txt", bytesOf("x"), dir, "");
                }, AppError.DENIED);
                store();
                assertEquals(1, DocumentService.list(ro, Const.OWNER_CUSTOMER, owner).length, "ReadOnly may list");
            });

            add("a file changed on disk fails the checksum with CONFLICT and an audit FAILED row", function():void {
                var id:Number = store();
                var fs:FileStream = new FileStream();
                fs.open(dir.resolvePath("DOC-000001.txt"), FileMode.WRITE);
                fs.writeUTFBytes("HELLO");
                fs.close();
                assertThrows(function():void { DocumentService.readBytes(csr, id, dir); }, AppError.CONFLICT);
                assertEquals(1, TestSupport.auditCount(db, "document.read", "FAILED"));
            });

            add("remove deletes the row and the file", function():void {
                var id:Number = store();
                DocumentService.remove(csr, id, dir);
                assertEquals(0, TestSupport.count(db, "document"));
                assertFalse(dir.resolvePath("DOC-000001.txt").exists);
                assertEquals(1, TestSupport.auditCount(db, "document.remove", "OK"));
                assertThrows(function():void { DocumentService.remove(csr, id, dir); }, AppError.NOT_FOUND);
            });

            add("a failed insert leaves no row and no file, and the name counter is given back", function():void {
                db.failOnSql = "INSERT INTO document";
                assertThrows(function():void { store(); }, AppError.DB);
                assertEquals(0, TestSupport.count(db, "document"));
                assertEquals(0, dir.getDirectoryListing().length, "orphan file deleted");
                var id:Number = store();
                assertEquals("DOC-000001.txt", String(db.scalar("SELECT stored_name FROM document WHERE id = :id", {id: id})));
            });

            add("templates: seedDefaults is idempotent and render fills tokens and lists the missing ones", function():void {
                TemplateService.seedDefaults(db);
                TemplateService.seedDefaults(db);
                assertEquals(5, TestSupport.count(db, "template"));
                var r:Object = TemplateService.render(csr, "welcome", {policy_no: "POL-1", customer_name: "Ada"});
                assertEquals("Welcome to your new policy POL-1", String(r.subject));
                assertEquals("effective_date,sender", (r.missing as Array).join(","));
                assertTrue(String(r.body).indexOf("{{effective_date}}") >= 0, "unknown tokens stay visible");
            });

            add("templates: save needs admin, and generateLetter refuses unfilled tokens then stores a txt document", function():void {
                TemplateService.seedDefaults(db);
                assertThrows(function():void { TemplateService.save(csr, "X1", "n", "s", "b"); }, AppError.DENIED);
                var admin:Context = TestSupport.adminCtx(db);
                TemplateService.save(admin, "x1", "Short", "Hi {{who}}", "Body for {{who}}");
                assertEquals("Hi {{who}}", String(TemplateService.get(csr, "X1").subject), "code is stored upper case");
                assertThrows(function():void {
                    TemplateService.generateLetter(csr, "X1", Const.OWNER_CUSTOMER, owner, {}, dir);
                }, AppError.VALIDATION);
                var id:Number = TemplateService.generateLetter(csr, "X1", Const.OWNER_CUSTOMER, owner, {who: "Ada"}, dir);
                var row:Object = db.one("SELECT filename, mime FROM document WHERE id = :id", {id: id});
                assertEquals("x1-2012-03-15.txt", String(row.filename));
                assertEquals("text/plain", String(row.mime));
            });
        }
    }
}
