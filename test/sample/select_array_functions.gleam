import birdie
import common
import gleam/list
import gleam/string
import suweal_gen

pub const input_table = "DEFINE TABLE post TYPE NORMAL SCHEMAFULL PERMISSIONS NONE;\n"
  <> "\n"
  <> "DEFINE FIELD title ON post TYPE string PERMISSIONS FULL;\n"
  <> "DEFINE FIELD views ON post TYPE int PERMISSIONS FULL;\n"
  <> "DEFINE FIELD tags ON post TYPE array<string> PERMISSIONS FULL;\n"

pub const input_comment_table = "DEFINE TABLE comment TYPE NORMAL SCHEMAFULL PERMISSIONS NONE;\n"
  <> "\n"
  <> "DEFINE FIELD post ON comment TYPE record<post> PERMISSIONS FULL;\n"
  <> "DEFINE FIELD score ON comment TYPE int PERMISSIONS FULL;\n"

pub const path_table = "./src/db/test/select_array_functions_post"

pub const path_comment_table = "./src/db/test/select_array_functions_comment"

pub const path = "./src/db/test/select_array_functions"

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
        suweal_gen.File(path: path_comment_table, content: input_comment_table),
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

pub fn select_array_len_test() {
  generate(
    "SELECT * FROM post WHERE array::len(tags) > $min && array::len($other) = 2;",
    "len",
  )
  |> birdie.snap("SelectArrayLen")
}

pub fn select_array_intersect_test() {
  generate(
    "SELECT * FROM post WHERE array::len(array::intersect(tags, $tags)) > 0;",
    "intersect",
  )
  |> birdie.snap("SelectArrayIntersect")
}

pub fn select_array_intersect_cast_test() {
  generate(
    "SELECT * FROM post WHERE array::len(array::intersect($a, <array<int>>$b)) > 0;",
    "intersect_cast",
  )
  |> birdie.snap("SelectArrayIntersectCast")
}

pub fn select_subquery_test() {
  generate(
    "SELECT * FROM post WHERE array::len((SELECT * FROM comment WHERE post = $id AND score > $min)) > $count;",
    "subquery",
  )
  |> birdie.snap("SelectSubquery")
}

pub fn select_subquery_unwrapped_test() {
  generate(
    "SELECT * FROM post WHERE array::len(SELECT * FROM comment WHERE score > $min LIMIT $limit) > 0;",
    "subquery_unwrapped",
  )
  |> birdie.snap("SelectSubqueryUnwrapped")
}

pub fn select_cast_in_function_test() {
  generate(
    "SELECT * FROM post WHERE string::lowercase(title) CONTAINS string::lowercase(<string>$query) && string::len(<string>$prefix) > 2 && count(<array<int>>$ids) = 1;",
    "cast_in_function",
  )
  |> birdie.snap("SelectCastInFunction")
}

pub fn select_string_lowercase_test() {
  generate(
    "SELECT * FROM post WHERE string::lowercase(title) CONTAINS string::lowercase($query) && string::lowercase(title) = $exact && string::lowercase($other) = title;",
    "string_lowercase",
  )
  |> birdie.snap("SelectStringLowercase")
}
