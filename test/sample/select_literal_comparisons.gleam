import birdie
import common
import gleam/list
import gleam/string
import suweal_gen

pub const input_table = "DEFINE TABLE post TYPE NORMAL SCHEMAFULL PERMISSIONS NONE;\n"
  <> "\n"
  <> "DEFINE FIELD title ON post TYPE string PERMISSIONS FULL;\n"
  <> "DEFINE FIELD views ON post TYPE int PERMISSIONS FULL;\n"
  <> "DEFINE FIELD free ON post TYPE bool PERMISSIONS FULL;\n"

pub const path_table = "./src/db/test/select_literal_comparisons_post"

pub const path = "./src/db/test/select_literal_comparisons"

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

pub fn select_literal_comparisons_test() {
  generate(
    "SELECT * FROM post WHERE ($free_only = false || free = true) && $name = 'post' && $count > 5 && $ratio <= 0.5;",
    "literals",
  )
  |> birdie.snap("SelectLiteralComparisons")
}

pub fn select_literal_comparisons_reversed_test() {
  generate(
    "SELECT * FROM post WHERE false = $free_only && 5 < $count && <float>$price < 5;",
    "reversed",
  )
  |> birdie.snap("SelectLiteralComparisonsReversed")
}
