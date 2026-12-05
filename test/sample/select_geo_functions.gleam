import birdie
import common
import gleam/list
import gleam/string
import suweal_gen

pub const input_table = "DEFINE TABLE post TYPE NORMAL SCHEMAFULL PERMISSIONS NONE;\n"
  <> "\n"
  <> "DEFINE FIELD title ON post TYPE string PERMISSIONS FULL;\n"
  <> "DEFINE FIELD views ON post TYPE int PERMISSIONS FULL;\n"
  <> "DEFINE FIELD position ON post TYPE geometry<point> PERMISSIONS FULL;\n"

pub const path_table = "./src/db/test/select_geo_functions_post"

pub const path = "./src/db/test/select_geo_functions"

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

pub fn select_geo_distance_test() {
  generate(
    "SELECT * FROM post WHERE geo::distance(position, $position) <= $radius;",
    "distance",
  )
  |> birdie.snap("SelectGeoDistance")
}

pub fn select_geo_distance_reversed_test() {
  generate(
    "SELECT * FROM post WHERE $radius >= geo::distance($position, position);",
    "distance_reversed",
  )
  |> birdie.snap("SelectGeoDistanceReversed")
}

pub fn select_geo_distance_without_field_test() {
  generate(
    "SELECT * FROM post WHERE geo::distance($from, $to) < 10 && geo::distance(<geometry<point>>$a, $b) < $max;",
    "distance_params",
  )
  |> birdie.snap("SelectGeoDistanceParams")
}
