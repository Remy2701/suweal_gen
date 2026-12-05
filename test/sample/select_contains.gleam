import birdie
import common
import gleam/list
import gleam/string
import suweal_gen

pub const input_table = "DEFINE TABLE post TYPE NORMAL SCHEMAFULL PERMISSIONS NONE;\n"
  <> "\n"
  <> "DEFINE FIELD title ON post TYPE string PERMISSIONS FULL;\n"
  <> "DEFINE FIELD tags ON post TYPE array<string> PERMISSIONS FULL;\n"

pub const path_table = "./src/db/test/select_contains_post"

pub const path = "./src/db/test/select_contains"

fn generate(input: String, name: String) {
  let assert Ok(#(content, _)) =
    suweal_gen.generate_files(
      common.Configuration(
        offstage: False,
        service: False,
        versioning: False,
        force: False,
        path: "./src",
      ),
      [
        suweal_gen.File(path: path_table, content: input_table),
        suweal_gen.File(path: path <> "_" <> name, content: input),
      ],
    )

  let assert Ok(focused) =
    list.find(content, fn(file) {
      string.starts_with(file.path, path <> "_" <> name)
    })
    as "No matching file found"

  focused.content
}

pub fn select_contains_test() {
  generate("SELECT * FROM post WHERE tags CONTAINS $tag;", "one")
  |> birdie.snap("SelectContains")
}

pub fn select_contains_all_test() {
  generate("SELECT * FROM post WHERE tags CONTAINS ALL $tags;", "all")
  |> birdie.snap("SelectContainsAll")
}

pub fn select_contains_none_test() {
  generate("SELECT * FROM post WHERE tags CONTAINS NONE $tags;", "none")
  |> birdie.snap("SelectContainsNone")
}
