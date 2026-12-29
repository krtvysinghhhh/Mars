"""Exercise library revisions through the encrypted CLI with disposable projects."""
import json
import unittest
import vault


class ProjectLibrary(unittest.TestCase):
    invoke = vault.Vault.invoke
    db = vault.Vault.db

    def setUp(self):
        vault.Vault.setUp(self)
        self.invoke("init", self.path)

    def change(self, data, fail=False):
        return self.db("library-change", data=json.dumps(data), fail=fail)

    def test_revisions_and_project_isolation(self):
        item = dict(kind="assistant", title="Proofreader", text="Check grammar.")
        saved, = self.change(item)
        self.assertEqual(saved["text"], item["text"])
        self.assertEqual(self.db("library"), [saved])
        self.assertEqual(self.db("memories"), [])
        self.assertEqual(self.invoke("db", self.path, "other", "library"), [])
        self.invoke("db", self.path, "other", "library-change", data=json.dumps(item))
        self.invoke("db", self.path, "other", "library-change", data=json.dumps(saved), fail=True)
        self.change(dict(item, title="proofreader"), fail=True)
        revised, = self.change(dict(saved, text="Check grammar and spelling."))
        self.change(saved, fail=True)
        self.change(dict(item, text=None), fail=True)
        deletion = dict(kind=saved["kind"], title=saved["title"], revision=saved["revision"], delete=True)
        self.change(deletion, fail=True)
        self.assertEqual(self.change(dict(deletion, revision=revised["revision"])), [])
        self.assertNotIn(item["text"].encode(), self.path.read_bytes())

    def test_bounds_and_collisions(self):
        item = dict(kind="summary", title="Notes", text="🌙" * 4096)
        for bad in [dict(text=" "), dict(text=item["text"] + "a"), dict(title="t"*121),
                    dict(kind="bad"), dict(title="a\nb")]:
            self.change(dict(item, **bad), fail=True)
        self.change(item)
        self.change(dict(item, kind="prompt"))
        self.assertEqual(len(self.db("library")), 2)
        self.db("remember", "library.assistant.notes", data="private")
        self.change(dict(item, kind="assistant"), fail=True)
        self.assertEqual(self.db("recall", "library.assistant.notes"), "private")


if __name__ == "__main__":
    unittest.main()
