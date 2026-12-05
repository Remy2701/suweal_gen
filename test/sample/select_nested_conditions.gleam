import birdie
import common
import gleam/list
import gleam/string
import suweal_gen

pub const input_table = "DEFINE TABLE post TYPE NORMAL SCHEMAFULL PERMISSIONS NONE;\n"
  <> "\n"
  <> "DEFINE FIELD title ON post TYPE string PERMISSIONS FULL;\n"
  <> "DEFINE FIELD views ON post TYPE int PERMISSIONS FULL;\n"
  <> "DEFINE FIELD note ON post TYPE none | string PERMISSIONS FULL;\n"

pub const path_table = "./src/db/test/select_nested_conditions_post"

pub const path = "./src/db/test/select_nested_conditions"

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

pub fn select_nested_conditions_test() {
  generate(
    "SELECT * FROM post WHERE title = $title || (views = $views && $views != NONE);",
    "one",
  )
  |> birdie.snap("SelectNestedConditions")
}

pub fn select_deeply_nested_conditions_test() {
  generate(
    "SELECT * FROM post WHERE (title = $title && (views > $min || ($max != NONE && views < $max))) || note = $note;",
    "deep",
  )
  |> birdie.snap("SelectDeeplyNestedConditions")
}

pub fn select_explicit_cast_conditions_test() {
  generate(
    "SELECT * FROM post WHERE (<string>$term = title || $term = NONE) && <int>$min_views < views && <bool>$flag;",
    "cast",
  )
  |> birdie.snap("SelectExplicitCastConditions")
}

pub fn select_cast_overrides_inference_test() {
  generate(
    "SELECT * FROM post WHERE views = <float>$views || (title = $title && <string>$title != NONE);",
    "override",
  )
  |> birdie.snap("SelectCastOverridesInference")
}
