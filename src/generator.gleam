import common.{type ParameterProperty, ParameterProperty}
import extractor
import gleam/dict
import gleam/float
import gleam/function
import gleam/io
import gleam/list
import gleam/option
import gleam/order
import gleam/pair
import gleam/result
import gleam/set
import gleam/string
import internal/builder/enum_decoder
import internal/builder/enum_definition
import internal/builder/enum_to_string
import internal/builder/parameters_builder
import internal/builder/query_builder
import internal/builder/table_spec
import internal/builder/type_decoder
import internal/builder/type_definition
import internal/builder/type_to_json
import internal/builder/type_to_surql
import omcg/id_case
import omcg/module
import omcg/module_common
import suweal/node
import suweal/surreal_ql
import suweal/surreal_type.{type SurrealType}

// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //
//                                         Dependencies                                          //
// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //

/// Collect the module prefixes of the linked enumerations (`prefix.Enum`) of the fields,
/// including those nested in objects.
fn linked_enum_prefixes(fields: List(extractor.TableField)) -> List(String) {
  list.flat_map(fields, fn(field) {
    let nested = linked_enum_prefixes(field.object_fields)

    case option.map(field.linked_enum, string.split_once(_, ".")) {
      option.Some(Ok(#(prefix, _))) -> [prefix, ..nested]
      _ -> nested
    }
  })
  |> list.unique
}

fn resolve_dependencies(
  module: module.Module,
  fields: List(extractor.TableField),
  tables: dict.Dict(String, extractor.TableInfo),
) -> #(module.Module, List(extractor.TableField)) {
  // Enumerations defined in another table (delegated tables) need that table's module
  let module =
    list.fold(linked_enum_prefixes(fields), module, fn(module, prefix) {
      module.add_import(module, ["#TABLE:" <> prefix])
    })

  list.fold(fields, #(module, []), fn(acc, field) {
    let #(module, fields) = acc

    let #(module, fields) = case field.type_ {
      surreal_type.Datetime -> #(module, list.append(fields, [field]))
      surreal_type.Option(surreal_type.Datetime) -> #(
        module
          |> module.add_import(["gleam", "option"]),
        list.append(fields, [field]),
      )
      surreal_type.Identifier(_) -> #(
        module.add_import(module, ["suweal", "identifier"]),
        list.append(fields, [field]),
      )
      surreal_type.Record(name) -> {
        let table = dict.get(tables, string.lowercase(name))

        #(
          module,
          list.append(fields, [
            extractor.TableField(..field, type_: case table {
              Ok(info) ->
                surreal_type.Record(
                  info.path
                  |> string.split("/")
                  |> list.last()
                  |> result.unwrap("??")
                  <> "."
                  <> id_case.string_to_pascal_case(name),
                )
              _ -> field.type_
            }),
          ]),
        )
      }
      surreal_type.Array(surreal_type.Record(name)) -> {
        let table = dict.get(tables, string.lowercase(name))

        #(
          module,
          list.append(fields, [
            extractor.TableField(..field, type_: case table {
              Ok(info) ->
                surreal_type.Array(surreal_type.Record(
                  info.path
                  |> string.split("/")
                  |> list.last()
                  |> result.unwrap("??")
                  <> "."
                  <> id_case.string_to_pascal_case(name),
                ))
              _ -> field.type_
            }),
          ]),
        )
      }
      surreal_type.Option(surreal_type.Record(name)) -> {
        let table = dict.get(tables, string.lowercase(name))
        #(
          module,
          list.append(fields, [
            extractor.TableField(..field, type_: case table {
              Ok(info) ->
                surreal_type.Option(surreal_type.Record(
                  info.path
                  |> string.split("/")
                  |> list.last()
                  |> result.unwrap("??")
                  <> "."
                  <> id_case.string_to_pascal_case(name),
                ))
              _ -> field.type_
            }),
          ]),
        )
      }
      surreal_type.Option(_) -> #(module, list.append(fields, [field]))
      surreal_type.Object -> #(module, list.append(fields, [field]))
      surreal_type.Point -> #(module, list.append(fields, [field]))
      _ -> #(module, list.append(fields, [field]))
    }

    #(module, fields)
  })
}

fn link_type(
  tables: dict.Dict(String, extractor.TableInfo),
  current: extractor.TableInfo,
  field: extractor.TableField,
) {
  ResolveTableFieldsResult(
    field: extractor.TableField(
      dependencies: field.dependencies,
      name: field.name,
      type_: case field.type_ {
        surreal_type.Int
        | surreal_type.Float
        | surreal_type.Bool
        | surreal_type.String
        | surreal_type.Datetime
        | surreal_type.None -> field.type_
        surreal_type.Identifier(inner) ->
          surreal_type.Identifier(
            id_case.namespace_of(current.path)
            <> "."
            <> id_case.string_to_pascal_case(inner),
          )
        surreal_type.Record(inner) ->
          case
            id_case.compare(current.name, id_case.identify_case(inner), True)
          {
            order.Eq ->
              surreal_type.Record(
                id_case.namespace_of(current.path)
                <> "."
                <> id_case.string_to_pascal_case(inner),
              )
            _ -> {
              let current = dict.get(tables, string.lowercase(inner))

              case current {
                Ok(current) ->
                  surreal_type.Record(
                    id_case.namespace_of(current.path)
                    <> "."
                    <> id_case.string_to_pascal_case(inner),
                  )
                _ -> {
                  io.println(
                    "Warning: Could not resolve table `" <> inner <> "`",
                  )
                  field.type_
                }
              }
            }
          }
        surreal_type.Option(_) -> field.type_
        surreal_type.Array(_) -> field.type_
        surreal_type.Point -> field.type_
        surreal_type.Object -> field.type_
        surreal_type.Duration -> field.type_
      },
      linked_enum: option.map(field.linked_enum, fn(enum) {
        case string.contains(enum, ".") {
          False -> id_case.namespace_of(current.path) <> "." <> enum
          True -> enum
        }
      }),
      object_fields: field.object_fields,
      raw_string: "__IGNORE__",
    ),
    dependencies: case field.type_ {
      surreal_type.Identifier(inner) ->
        case id_case.compare(current.name, id_case.identify_case(inner), True) {
          order.Eq -> set.from_list([id_case.to_gleam_path(current.path)])
          _ -> {
            let current = dict.get(tables, string.lowercase(inner))

            case current {
              Ok(current) ->
                set.from_list([
                  id_case.to_gleam_path(current.path),
                ])
              _ -> {
                io.println("Warning: Could not resolve table `" <> inner <> "`")
                set.new()
              }
            }
          }
        }
      surreal_type.Record(inner) ->
        case id_case.compare(current.name, id_case.identify_case(inner), True) {
          order.Eq -> set.from_list([id_case.to_gleam_path(current.path)])
          _ -> {
            let current = dict.get(tables, string.lowercase(inner))

            case current {
              Ok(current) ->
                set.from_list([
                  id_case.to_gleam_path(current.path),
                ])
              _ -> {
                io.println("Warning: Could not resolve table `" <> inner <> "`")
                set.new()
              }
            }
          }
        }
      _ -> set.new()
    },
  )
}

type ResolveTableFieldsResult {
  ResolveTableFieldsResult(
    field: extractor.TableField,
    dependencies: set.Set(String),
  )
}

fn add_dependencies(
  result: ResolveTableFieldsResult,
  dependencies: set.Set(String),
) {
  ResolveTableFieldsResult(
    ..result,
    dependencies: set.union(result.dependencies, dependencies),
  )
}

// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //
//                                         Nested Fields                                         //
// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //

fn generate_nest_field(
  config: common.Configuration,
  field: extractor.TableField,
) -> Result(module.Module, Nil) {
  case field.object_fields {
    [] -> Error(Nil)
    fields -> {
      let name = id_case.string_to_space_case(field.name)
      let module =
        module.root.create()
        |> list.fold(
          fields |> list.filter_map(generate_nest_field(config, _)),
          _,
          module.root.add,
        )
        |> module.root.add(module.section_comment(name))
        |> module.root.add(type_definition.generate(field.name, fields))
        |> module.root.add(type_decoder.generate(
          config,
          field.name,
          fields,
          field.name <> "_",
        ))
        |> module.root.add(type_to_json.generate(
          config,
          field.name,
          fields,
          field.name <> "_",
        ))
        |> module.root.add(type_to_surql.generate(
          field.name,
          fields,
          field.name <> "_",
        ))

      Ok(module)
    }
  }
}

// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //
//                                       Fields Resolution                                       //
// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //

fn resolve_table_fields(
  tables: dict.Dict(String, extractor.TableInfo),
  current: extractor.TableInfo,
  node: node.Node,
) -> Result(ResolveTableFieldsResult, _) {
  case node {
    node.Identifier(name) ->
      current.fields
      |> list.find(fn(f) { f.name == name })
      |> result.map(link_type(tables, current, _))
    node.WrappedNode(inner) -> resolve_table_fields(tables, current, inner)
    node.Self ->
      Ok(ResolveTableFieldsResult(
        field: extractor.TableField(
          dependencies: [],
          name: "self",
          type_: surreal_type.Record(id_case.to_pascal_case(current.name).value),
          linked_enum: option.None,
          object_fields: [],
          raw_string: "__IGNORE__",
        ),
        dependencies: set.new(),
      ))
    node.Object(fields) -> {
      use resolved_fields <- result.try(
        list.try_map(fields, fn(field) {
          use resolved <- result.try(resolve_table_fields(
            tables,
            current,
            field.1,
          ))

          Ok(
            ResolveTableFieldsResult(
              ..resolved,
              field: extractor.TableField(..resolved.field, name: field.0),
            ),
          )
        }),
      )

      Ok(ResolveTableFieldsResult(
        extractor.TableField(
          dependencies: [],
          name: node.to_string(node),
          type_: surreal_type.Object,
          linked_enum: option.None,
          object_fields: list.map(resolved_fields, fn(result) { result.field }),
          raw_string: "__IGNORE__",
        ),
        dependencies: list.map(resolved_fields, fn(result) {
          result.dependencies
        })
          |> list.fold(set.new(), set.union),
      ))
    }
    node.BinaryOperator(
      lhs: node.Identifier("array"),
      operator: node.NamespaceAccess,
      rhs: node.FunctionCall(node: node.Identifier("complement"), arguments:),
    ) -> {
      case arguments {
        [first, ..] -> {
          use resolved <- result.try(resolve_table_fields(
            tables,
            current,
            first,
          ))

          Ok(ResolveTableFieldsResult(
            field: extractor.TableField(
              ..resolved.field,
              name: node.to_string(node),
            ),
            dependencies: resolved.dependencies,
          ))
        }
        _ -> {
          io.println(
            "Warning: calling array::complement with no arguments: "
            <> node.to_string(node),
          )
          Error(Nil)
        }
      }
    }
    node.FunctionCall(node: node.Identifier("count"), ..) -> {
      Ok(ResolveTableFieldsResult(
        field: extractor.TableField(
          dependencies: [],
          name: "count",
          type_: surreal_type.Int,
          linked_enum: option.None,
          object_fields: [],
          raw_string: "__IGNORE__",
        ),
        dependencies: set.new(),
      ))
    }
    node.BinaryOperator(lhs:, operator:, rhs:) -> {
      use resolved_lhs <- result.try(
        resolve_table_fields(tables, current, lhs)
        |> result.map_error(fn(_) {
          io.println(
            "Warning: failed to resolve left-hand side of binary operator: "
            <> node.to_string(lhs),
          )
        }),
      )

      case operator {
        node.RelationTo | node.RelationFrom | node.RelationToFrom -> {
          case rhs {
            node.Identifier(relation) ->
              case dict.get(tables, relation) {
                Ok(table) ->
                  Ok(ResolveTableFieldsResult(
                    field: extractor.TableField(
                      dependencies: [],
                      name: relation,
                      type_: surreal_type.Array(surreal_type.Record(
                        id_case.namespace_of(table.path)
                        <> "."
                        <> id_case.to_pascal_case(table.name).value,
                      )),
                      linked_enum: option.None,
                      object_fields: [],
                      raw_string: "__IGNORE__",
                    ),
                    dependencies: resolved_lhs.dependencies,
                  ))
                _ -> {
                  io.println(
                    "Warning: unknown table for relation operator: " <> relation,
                  )
                  Error(Nil)
                }
              }
            _ -> {
              io.println(
                "Warning: unsupported right-hand side for relation operator: "
                <> node.to_string(rhs),
              )
              Error(Nil)
            }
          }
        }
        node.Access ->
          case resolved_lhs.field.type_ {
            surreal_type.Array(surreal_type.Record(inner)) -> {
              use table <- result.try(dict.get(
                tables,
                id_case.without_namespace(inner),
              ))

              resolve_table_fields(tables, table, rhs)
              |> result.map(fn(result) {
                ResolveTableFieldsResult(
                  ..result,
                  field: extractor.TableField(
                    ..result.field,
                    type_: surreal_type.Array(result.field.type_),
                  ),
                )
                |> add_dependencies(resolved_lhs.dependencies)
              })
            }
            surreal_type.Option(surreal_type.Record(inner)) -> {
              use table <- result.try(dict.get(
                tables,
                id_case.without_namespace(inner),
              ))

              resolve_table_fields(tables, table, rhs)
              |> result.map(fn(result) {
                ResolveTableFieldsResult(
                  ..result,
                  field: extractor.TableField(
                    ..result.field,
                    type_: surreal_type.Option(result.field.type_),
                  ),
                )
                |> add_dependencies(resolved_lhs.dependencies)
              })
            }
            surreal_type.Record(inner) -> {
              use table <- result.try(dict.get(
                tables,
                id_case.string_to_snake_case(id_case.without_namespace(inner)),
              ))

              resolve_table_fields(tables, table, rhs)
              |> result.map(add_dependencies(_, resolved_lhs.dependencies))
            }
            _ -> {
              io.println(
                "Warning: unsupported left-hand side for access operator: "
                <> node.to_string(lhs),
              )
              Error(Nil)
            }
          }
        node.Indexing -> {
          case resolved_lhs.field.type_ {
            surreal_type.Array(inner) ->
              Ok(ResolveTableFieldsResult(
                field: extractor.TableField(
                  dependencies: resolved_lhs.field.dependencies,
                  name: node.to_string(node),
                  type_: inner,
                  linked_enum: resolved_lhs.field.linked_enum,
                  object_fields: resolved_lhs.field.object_fields,
                  raw_string: "__IGNORE__",
                ),
                dependencies: resolved_lhs.dependencies,
              ))
            _ -> {
              io.println(
                "Warning: indexing of non array type `"
                <> node.to_string(lhs)
                <> "`",
              )
              Error(Nil)
            }
          }
        }
        _ -> {
          io.println(
            "Warning: unsupported operator '"
            <> string.inspect(operator)
            <> "' for field resolution: "
            <> node.to_string(node),
          )
          Error(Nil)
        }
      }
    }
    node.Array(elements) -> {
      use resolved <- result.try(
        list.try_map(elements, fn(element) {
          use resolved <- result.try(resolve_table_fields(
            tables,
            current,
            element,
          ))

          Ok(
            ResolveTableFieldsResult(
              ..resolved,
              field: extractor.TableField(
                ..resolved.field,
                name: node.to_string(element),
              ),
            ),
          )
        }),
      )

      let types = list.map(resolved, fn(e) { e.field.type_ }) |> list.unique()
      case types {
        [] -> {
          io.println(
            "Warning: no type resolved for `" <> node.to_string(node) <> "`",
          )
          Error(Nil)
        }
        [value] ->
          Ok(ResolveTableFieldsResult(
            extractor.TableField(
              dependencies: [],
              name: node.to_string(node),
              type_: surreal_type.Array(value),
              linked_enum: option.None,
              object_fields: [],
              raw_string: "__IGNORE__",
            ),
            dependencies: list.map(resolved, fn(it) { it.dependencies })
              |> list.fold(set.new(), set.union),
          ))
        _ -> {
          io.println(
            "Warning: multiple types resolved for `"
            <> node.to_string(node)
            <> "`: "
            <> string.inspect(
              list.map(types, fn(t) {
                module.module_node_to_string(surreal_type.to_gleam_type(t))
              }),
            ),
          )
          Error(Nil)
        }
      }
    }
    _ -> {
      io.println(
        "Warning: unsupported node type for field resolution: "
        <> node.to_string(node),
      )
      Error(Nil)
    }
  }
}

fn pick_field(
  fields: List(extractor.TableField),
  node: node.Node,
) -> Result(extractor.TableField, Nil) {
  case node {
    node.Identifier(name) -> list.find(fields, fn(f) { f.name == name })
    node.BinaryOperator(lhs: lhs, operator: node.Access, rhs: rhs) ->
      pick_field(fields, lhs)
      |> result.try(fn(field) { pick_field(field.object_fields, rhs) })
    _ -> Error(Nil)
  }
}

/// Where the type of a parameter comes from.
///
/// An `Explicit` type (e.g. from a cast `<int>$param`) always wins over an `Inferred` one
/// when the same parameter is used multiple times.
type TypeSource {
  Inferred
  Explicit
}

/// A parameter found in a query along with how its type was determined.
type ParameterInference {
  ParameterInference(property: ParameterProperty, source: TypeSource)
}

fn inferred(property: ParameterProperty) -> ParameterInference {
  ParameterInference(property:, source: Inferred)
}

fn explicit(property: ParameterProperty) -> ParameterInference {
  ParameterInference(property:, source: Explicit)
}

fn simple_parameter(name: String, type_: SurrealType) -> ParameterInference {
  inferred(ParameterProperty(
    name: name,
    type_: type_,
    linked_enum: option.None,
    dependencies: [],
    nested: option.None,
  ))
}

/// Extracts the parameter (and its explicit type, when cast) from an operand.
///
/// `$name` -> `#(name, None)`, `<type>$name` -> `#(name, Some(type))`.
fn operand_parameter(
  node: node.Node,
) -> Result(#(String, option.Option(SurrealType)), Nil) {
  case node {
    node.Parameter(name) -> Ok(#(name, option.None))
    node.Casting(type_:, expression:) ->
      operand_parameter(expression)
      |> result.map(fn(parameter) { #(parameter.0, option.Some(type_)) })
    node.WrappedNode(inner) -> operand_parameter(inner)
    _ -> Error(Nil)
  }
}

fn is_none(node: node.Node) -> Bool {
  case node {
    node.None -> True
    node.WrappedNode(inner) -> is_none(inner)
    _ -> False
  }
}

/// Builds the parameter property for a parameter compared against a table field.
fn field_parameter(
  name: String,
  f: extractor.TableField,
  tables: dict.Dict(String, extractor.TableInfo),
  namespace: String,
) -> ParameterProperty {
  case f.name, f.type_ {
    "id", surreal_type.Identifier(identifier_name) -> {
      case string.contains(identifier_name, ".") {
        True ->
          ParameterProperty(
            name: name,
            type_: f.type_,
            linked_enum: option.None,
            dependencies: [],
            nested: option.None,
          )
        _ ->
          ParameterProperty(
            name: name,
            type_: surreal_type.Identifier(namespace <> "." <> identifier_name),
            linked_enum: option.None,
            dependencies: [],
            nested: option.None,
          )
      }
    }
    _, surreal_type.Record(record_name) ->
      case dict.get(tables, record_name) {
        Ok(info) ->
          ParameterProperty(
            name: name,
            type_: surreal_type.Identifier(
              id_case.namespace_of(info.path)
              <> "."
              <> id_case.string_to_pascal_case(record_name),
            ),
            linked_enum: option.None,
            dependencies: [],
            nested: option.None,
          )
        _ ->
          ParameterProperty(
            name: name,
            type_: surreal_type.Identifier(name),
            linked_enum: option.None,
            dependencies: [],
            nested: option.None,
          )
      }
    _, surreal_type.String ->
      ParameterProperty(
        name: name,
        type_: surreal_type.String,
        linked_enum: option.map(f.linked_enum, fn(enum) {
          case string.contains(enum, ".") {
            False -> namespace <> "." <> id_case.string_to_pascal_case(enum)
            True -> enum
          }
        }),
        dependencies: f.dependencies,
        nested: option.None,
      )
    _, surreal_type.Option(surreal_type.String) ->
      ParameterProperty(
        name: name,
        type_: surreal_type.Option(surreal_type.String),
        linked_enum: option.map(f.linked_enum, fn(enum) {
          case string.contains(enum, ".") {
            False -> namespace <> "." <> id_case.string_to_pascal_case(enum)
            True -> enum
          }
        }),
        dependencies: f.dependencies,
        nested: option.None,
      )
    _, surreal_type.Object ->
      ParameterProperty(
        name: name,
        type_: f.type_,
        linked_enum: option.None,
        dependencies: [],
        nested: case f.object_fields {
          [] -> option.None
          _ ->
            option.Some(
              namespace <> "." <> id_case.string_to_pascal_case(f.name),
            )
        },
      )
    _, _ ->
      ParameterProperty(
        name: name,
        type_: f.type_,
        linked_enum: option.None,
        dependencies: [],
        nested: option.None,
      )
  }
}

/// Matches a call to a function of the given namespace, e.g. `array::len($tags)`.
fn namespaced_function(
  namespace: String,
  node: node.Node,
) -> Result(#(String, List(node.Node)), Nil) {
  case node {
    node.BinaryOperator(
      lhs: node.Identifier(lhs),
      operator: node.NamespaceAccess,
      rhs: node.FunctionCall(node: node.Identifier(name), arguments:),
    )
      if lhs == namespace
    -> Ok(#(name, arguments))
    node.WrappedNode(inner) -> namespaced_function(namespace, inner)
    _ -> Error(Nil)
  }
}

fn array_function(node: node.Node) -> Result(#(String, List(node.Node)), Nil) {
  namespaced_function("array", node)
}

fn geo_function(node: node.Node) -> Result(#(String, List(node.Node)), Nil) {
  namespaced_function("geo", node)
}

fn string_function(node: node.Node) -> Result(#(String, List(node.Node)), Nil) {
  namespaced_function("string", node)
}

/// The type of a raw value, e.g. `'text'`, `false` or `5`.
fn literal_type(node: node.Node) -> Result(SurrealType, Nil) {
  case node {
    node.Value(surreal_ql.String(_)) -> Ok(surreal_type.String)
    node.Value(surreal_ql.Int(_)) -> Ok(surreal_type.Int)
    node.Value(surreal_ql.Float(_)) -> Ok(surreal_type.Float)
    node.Value(surreal_ql.Bool(_)) -> Ok(surreal_type.Bool)
    node.Value(surreal_ql.Datetime(_)) -> Ok(surreal_type.Datetime)
    // Numbers are parsed as floats and can be coerced to both types, a whole number is
    // assumed to be an integer (use a cast otherwise, e.g. `<float>$price < 5`).
    node.Number(value) ->
      case float.floor(value) == value {
        True -> Ok(surreal_type.Int)
        False -> Ok(surreal_type.Float)
      }
    node.WrappedNode(inner) -> literal_type(inner)
    _ -> Error(Nil)
  }
}

/// The type returned by a function call, when it is known regardless of its arguments.
fn function_result_type(node: node.Node) -> Result(SurrealType, Nil) {
  case array_function(node), string_function(node), geo_function(node) {
    Ok(#("len", _)), _, _ -> Ok(surreal_type.Int)
    _, Ok(#("lowercase", _)), _ -> Ok(surreal_type.String)
    _, _, Ok(#("distance", _)) -> Ok(surreal_type.Float)
    _, _, _ -> Error(Nil)
  }
}

/// The geometry type of an expression, used to type the other arguments of geo functions
/// which operate on geometries of the same type (e.g. `geo::distance`).
fn geometry_type_of(
  node: node.Node,
  table_info: extractor.TableInfo,
) -> Result(SurrealType, Nil) {
  case node {
    node.Casting(type_:, ..) -> Ok(type_)
    node.WrappedNode(inner) -> geometry_type_of(inner, table_info)
    _ ->
      pick_field(table_info.fields, node)
      |> result.map(fn(f) {
        case f.type_ {
          surreal_type.Option(inner) -> inner
          type_ -> type_
        }
      })
  }
}

/// The array type of an expression, used to type the other arguments of array functions
/// which require all of their arguments to be of the same type (e.g. `array::intersect`).
fn array_type_of(
  node: node.Node,
  table_info: extractor.TableInfo,
) -> Result(SurrealType, Nil) {
  case node, array_function(node) {
    node.Casting(type_:, ..), _ -> Ok(type_)
    node.WrappedNode(inner), _ -> array_type_of(inner, table_info)
    _, Ok(#("intersect", arguments)) ->
      list.find_map(arguments, array_type_of(_, table_info))
    _, _ ->
      pick_field(table_info.fields, node)
      |> result.try(fn(f) {
        case f.type_ {
          surreal_type.Array(_) as type_
          | surreal_type.Option(surreal_type.Array(_) as type_) -> Ok(type_)
          _ -> Error(Nil)
        }
      })
  }
}

/// Extracts the parameter of a comparison `lhs <op> rhs`, the parameter can be on either side
/// and can be cast (`<int>$param`).
fn extract_comparison_parameter(
  lhs: node.Node,
  rhs: node.Node,
  operator: node.Operator,
  table_info: extractor.TableInfo,
  tables: dict.Dict(String, extractor.TableInfo),
  namespace: String,
) -> Result(List(ParameterInference), Nil) {
  // The parameter is preferably the rhs, otherwise the lhs.
  // Parameters nested in function calls on either side (e.g. `array::len($tags) > 0`).
  let nested = fn(node) {
    extract_parameters(node, Error(Nil), table_info, tables, namespace)
    |> result.unwrap([])
  }
  let own = fn(parameter: #(String, option.Option(SurrealType)), other) {
    extract_own_comparison_parameter(
      parameter.0,
      parameter.1,
      other,
      operator,
      table_info,
      tables,
      namespace,
    )
  }
  // Parameters are listed in the order they appear in the query.
  case operand_parameter(rhs), operand_parameter(lhs) {
    Ok(parameter), _ ->
      own(parameter, lhs)
      |> result.map(fn(own) { list.flatten([nested(lhs), own]) })
    _, Ok(parameter) ->
      own(parameter, rhs)
      |> result.map(fn(own) { list.flatten([own, nested(rhs)]) })
    _, _ -> Ok(list.append(nested(lhs), nested(rhs)))
  }
}

fn extract_own_comparison_parameter(
  name: String,
  cast: option.Option(SurrealType),
  other: node.Node,
  operator: node.Operator,
  table_info: extractor.TableInfo,
  tables: dict.Dict(String, extractor.TableInfo),
  namespace: String,
) -> Result(List(ParameterInference), Nil) {
  let is_equality = operator == node.Equal || operator == node.NotEqual

  case cast, is_equality && is_none(other) {
    // `$param = NONE`, the parameter is nullable but its inner type is unknown.
    option.None, True ->
      Ok([simple_parameter(name, surreal_type.Option(surreal_type.None))])
    option.Some(type_), True ->
      Ok([explicit(simple_parameter(name, surreal_type.Option(type_)).property)])
    // `<type>$param = field`, the cast fully determines the type.
    option.Some(type_), False ->
      Ok([explicit(simple_parameter(name, type_).property)])
    // `$param = array::len(...)` or `$param = false`, the type is given by the function or the
    // value, otherwise
    // `$param = field`, figure out the type of the field.
    option.None, False ->
      case function_result_type(other) |> result.or(literal_type(other)) {
        Ok(type_) -> Ok([simple_parameter(name, type_)])
        Error(_) ->
          pick_field(table_info.fields, other)
          |> result.map(field_parameter(name, _, tables, namespace))
          |> result.unwrap(ParameterProperty(
            name: name,
            type_: surreal_type.Object,
            linked_enum: option.None,
            dependencies: [],
            nested: option.None,
          ))
          |> inferred
          |> list.wrap
          |> Ok
      }
  }
}

/// The arguments of a call to a namespaced function, e.g. `string::lowercase($query)`.
fn namespaced_function_arguments(
  node: node.Node,
) -> Result(List(node.Node), Nil) {
  case node {
    node.BinaryOperator(
      operator: node.NamespaceAccess,
      rhs: node.FunctionCall(arguments:, ..),
      ..,
    ) -> Ok(arguments)
    node.WrappedNode(inner) -> namespaced_function_arguments(inner)
    _ -> Error(Nil)
  }
}

/// Extracts the parameters of function arguments whose type cannot be inferred from the
/// function, which means they are only typed when explicitly cast.
fn extract_function_arguments(
  arguments: List(node.Node),
  table_info: extractor.TableInfo,
  tables: dict.Dict(String, extractor.TableInfo),
  namespace: String,
) -> Result(List(ParameterInference), Nil) {
  arguments
  |> list.filter_map(extract_parameters(
    _,
    Error(Nil),
    table_info,
    tables,
    namespace,
  ))
  |> list.flatten()
  |> Ok
}

/// Extracts the parameters from a given node based on the expected type and table information.
fn extract_parameters(
  node: node.Node,
  expected_type: Result(SurrealType, Nil),
  table_info: extractor.TableInfo,
  tables: dict.Dict(String, extractor.TableInfo),
  namespace: String,
) -> Result(List(ParameterInference), Nil) {
  case node {
    // Equality | Comparison check for parameters `lhs >= rhs`
    node.BinaryOperator(lhs:, operator: node.Equal as operator, rhs:)
    | node.BinaryOperator(lhs:, operator: node.NotEqual as operator, rhs:)
    | node.BinaryOperator(lhs:, operator: node.GreaterThan as operator, rhs:)
    | node.BinaryOperator(
        lhs:,
        operator: node.GreaterThanOrEqual as operator,
        rhs:,
      )
    | node.BinaryOperator(lhs:, operator: node.LessThan as operator, rhs:)
    | node.BinaryOperator(
        lhs:,
        operator: node.LessThanOrEqual as operator,
        rhs:,
      ) ->
      extract_comparison_parameter(
        lhs,
        rhs,
        operator,
        table_info,
        tables,
        namespace,
      )
    // Containment checks `lhs CONTAINS $value`, `lhs CONTAINS ALL $values`
    // and `lhs CONTAINS NONE $values`.
    node.BinaryOperator(lhs:, operator: node.Contains as operator, rhs:)
    | node.BinaryOperator(lhs:, operator: node.ContainsAll as operator, rhs:)
    | node.BinaryOperator(lhs:, operator: node.ContainsNone as operator, rhs:) -> {
      case operand_parameter(rhs) {
        // Not a parameter, but it can contain some (e.g. `string::lowercase(<string>$query)`).
        Error(_) ->
          [lhs, rhs]
          |> list.filter_map(extract_parameters(
            _,
            Error(Nil),
            table_info,
            tables,
            namespace,
          ))
          |> list.flatten()
          |> Ok
        Ok(#(name, cast)) ->
          Ok(case cast {
            option.Some(type_) -> [
              explicit(simple_parameter(name, type_).property),
            ]
            option.None -> {
              let is_single = operator == node.Contains
              let type_ =
                pick_field(table_info.fields, lhs)
                |> result.map(fn(f) {
                  case f.type_, is_single {
                    surreal_type.Array(inner), True
                    | surreal_type.Option(surreal_type.Array(inner)), True
                    -> inner
                    surreal_type.Option(inner), False -> inner
                    other, False -> other
                    other, True -> other
                  }
                })
                |> result.unwrap(surreal_type.Object)
              [simple_parameter(name, type_)]
            }
          })
      }
    }
    // And | Or logical operators for combining conditions, each side is inferred independently
    // (and can itself be nested) and the results are merged by `complete_parameter_extraction`.
    node.BinaryOperator(lhs:, operator: node.And, rhs:)
    | node.BinaryOperator(lhs:, operator: node.Or, rhs:) ->
      [
        extract_parameters(lhs, Error(Nil), table_info, tables, namespace),
        extract_parameters(rhs, Error(Nil), table_info, tables, namespace),
      ]
      |> list.filter_map(function.identity)
      |> list.flatten()
      |> Ok
    // `array::len($array)`, the argument is an array of unknown type.
    // `array::intersect(a, b)`, all the arguments share the same array type.
    // `string::lowercase($string)`, the argument is a string.
    node.BinaryOperator(operator: node.NamespaceAccess, ..) ->
      case array_function(node), string_function(node) {
        _, Ok(#("lowercase", [argument])) ->
          extract_parameters(
            argument,
            Ok(surreal_type.String),
            table_info,
            tables,
            namespace,
          )
        Ok(#("len", [argument])), _ ->
          extract_parameters(
            argument,
            Ok(surreal_type.Array(surreal_type.Object)),
            table_info,
            tables,
            namespace,
          )
        Ok(#("intersect", arguments)), _ -> {
          let type_ =
            list.find_map(arguments, array_type_of(_, table_info))
            |> result.or(expected_type)
            |> result.unwrap(surreal_type.Array(surreal_type.Object))
          arguments
          |> list.filter_map(extract_parameters(
            _,
            Ok(type_),
            table_info,
            tables,
            namespace,
          ))
          |> list.flatten()
          |> Ok
        }
        _, _ ->
          case geo_function(node), namespaced_function_arguments(node) {
            // `geo::distance(a, b)`, both arguments are of the same geometry type.
            Ok(#("distance", arguments)), _ -> {
              let type_ =
                list.find_map(arguments, geometry_type_of(_, table_info))
                |> result.unwrap(surreal_type.Point)
              arguments
              |> list.filter_map(extract_parameters(
                _,
                Ok(type_),
                table_info,
                tables,
                namespace,
              ))
              |> list.flatten()
              |> Ok
            }
            // Any other namespaced function, e.g. `string::len(<string>$query)`.
            _, Ok(arguments) ->
              extract_function_arguments(
                arguments,
                table_info,
                tables,
                namespace,
              )
            _, Error(_) -> Error(Nil)
          }
      }
    // Function call `function(<string>$query)`.
    node.FunctionCall(arguments:, ..) ->
      extract_function_arguments(arguments, table_info, tables, namespace)
    // Nested query `SELECT ... FROM table WHERE ...`, its conditions refer to its own table
    // rather than the one of the enclosing query.
    node.Select(table:, where:, limit:, ..) ->
      case dict.get(tables, table) {
        Ok(sub_table_info) -> {
          let sub_namespace = id_case.namespace_of(sub_table_info.path)
          [
            option.to_result(where, Nil)
              |> result.map(pair.new(_, surreal_type.Bool)),
            option.to_result(limit, Nil)
              |> result.map(pair.new(_, surreal_type.Int)),
          ]
          |> list.filter_map(function.identity)
          |> list.filter_map(fn(item) {
            extract_parameters(
              item.0,
              Ok(item.1),
              sub_table_info,
              tables,
              sub_namespace,
            )
          })
          |> list.flatten()
          |> Ok
        }
        Error(_) -> {
          io.println("Warning: unknown table in nested query: " <> table)
          Error(Nil)
        }
      }
    // Cast parameter `<type>${name}`, the cast gives the type directly.
    node.Casting(type_:, expression: node.Parameter(name)) ->
      Ok([explicit(simple_parameter(name, type_).property)])
    // Single parameter `${name}`
    node.Parameter(name) ->
      case expected_type {
        Ok(type_) -> Ok([simple_parameter(name, type_)])
        _ -> Error(Nil)
      }
    // Wrapped node containing another node `({inner})`.
    node.WrappedNode(inner) ->
      extract_parameters(inner, expected_type, table_info, tables, namespace)
    _ -> Error(Nil)
  }
}

/// Merges the occurrences of each parameter into a single property.
///
/// - An explicit type wins over an inferred one.
/// - A `none` check (`$param != NONE`) makes the parameter optional.
fn complete_parameter_extraction(
  parameters: List(ParameterInference),
) -> List(ParameterProperty) {
  list.fold(parameters, [], fn(acc: List(ParameterInference), param) {
    case
      list.find(acc, fn(item) { item.property.name == param.property.name })
    {
      Ok(previous) ->
        list.filter(acc, fn(p) { p.property.name != param.property.name })
        |> list.append([merge_inference(previous, param)])
      Error(_) -> list.append(acc, [param])
    }
  })
  |> list.map(fn(inference) { inference.property })
}

fn merge_inference(
  previous: ParameterInference,
  next: ParameterInference,
) -> ParameterInference {
  let is_none_check = fn(type_) {
    type_ == surreal_type.Option(surreal_type.None)
  }
  let merge_types = fn(previous: SurrealType, next: SurrealType) {
    case previous, next {
      surreal_type.Option(surreal_type.None), surreal_type.Option(inner) ->
        surreal_type.Option(inner)
      surreal_type.Option(surreal_type.None), inner ->
        surreal_type.Option(inner)
      surreal_type.Option(inner), surreal_type.Option(surreal_type.None) ->
        surreal_type.Option(inner)
      inner, surreal_type.Option(surreal_type.None) ->
        surreal_type.Option(inner)
      a, b if a == b -> a
      _, b -> b
    }
  }

  case previous.source, next.source {
    // The explicit type is kept, only nullability is propagated.
    Explicit, Inferred ->
      case is_none_check(next.property.type_) {
        True ->
          ParameterInference(
            ..previous,
            property: ParameterProperty(
              ..previous.property,
              type_: merge_types(previous.property.type_, next.property.type_),
            ),
          )
        False -> previous
      }
    Inferred, Explicit ->
      case is_none_check(previous.property.type_) {
        True ->
          ParameterInference(
            ..next,
            property: ParameterProperty(
              ..next.property,
              type_: merge_types(previous.property.type_, next.property.type_),
            ),
          )
        False -> next
      }
    _, _ ->
      ParameterInference(
        ..next,
        property: ParameterProperty(
          ..next.property,
          type_: merge_types(previous.property.type_, next.property.type_),
        ),
      )
  }
}

// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //
//                                         Normal Table                                          //
// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //

fn do_define_normal_table_node(
  config: common.Configuration,
  node: node.Node,
  tables: dict.Dict(String, extractor.TableInfo),
) -> Result(module.Module, String) {
  let assert node.DefineTable(name:, ..) = node
  use info <- result.try(
    dict.get(tables, name)
    |> result.replace_error("Unknown table for field: " <> name),
  )

  let module =
    module.root.create()
    |> list.fold(
      info.fields
        |> list.filter_map(generate_nest_field(config, _)),
      _,
      module.root.add,
    )
    |> module.root.add(
      module.const_definition.create("table_name", module.literal.string(name))
      |> module.const_definition.public(),
    )
    |> list.fold(info.enums, _, fn(module, entry) {
      let #(enum_name, values) = entry
      module
      |> module.root.add(enum_definition.generate(enum_name, values))
      |> module.root.add(enum_to_string.generate(enum_name, values))
      |> module.root.add(enum_decoder.generate(config, enum_name, values))
    })

  let #(module, fields) = resolve_dependencies(module, info.fields, tables)

  let module =
    module
    |> module.root.add(
      module.section_comment(id_case.string_to_space_case(name)),
    )
    |> module.root.add(type_definition.generate(name, fields))
    |> module.root.add(type_decoder.generate(config, name, fields, ""))
    |> module.root.add(type_to_json.generate(config, name, fields, ""))
    |> module.root.add(type_to_surql.generate(name, fields, ""))
    |> module.root.add(table_spec.generate(config, name))

  Ok(module)
}

// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //
//                                        Relation Table                                         //
// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //

fn do_define_relation_table_node(
  config: common.Configuration,
  node: node.Node,
  tables: dict.Dict(String, extractor.TableInfo),
) -> Result(module.Module, String) {
  let assert node.DefineTable(name:, ..) = node
  use info <- result.try(
    dict.get(tables, name)
    |> result.replace_error("Unknown table for field: " <> name),
  )

  let module = module.root.create()

  // Generate `table_name` constant
  let module =
    module
    |> module.root.add(
      module.const_definition.create("table_name", module.literal.string(name))
      |> module.const_definition.public(),
    )

  // Generate enum definitions, `to_string` functions and decoders
  let module =
    list.fold(info.enums, module, fn(module, entry) {
      let #(enum_name, values) = entry
      module
      |> module.root.add(enum_definition.generate(enum_name, values))
      |> module.root.add(enum_to_string.generate(enum_name, values))
      |> module.root.add(enum_decoder.generate(config, enum_name, values))
    })

  let #(module, fields) = resolve_dependencies(module, info.fields, tables)

  // Generate table type definition, decoder, `to_json` and `to_surql` functions
  let module =
    module
    |> module.root.add(
      module.section_comment(id_case.string_to_space_case(name)),
    )
    |> module.root.add(type_definition.generate(name, fields))
    |> module.root.add(type_decoder.generate(config, name, fields, ""))
    |> module.root.add(type_to_json.generate(config, name, fields, ""))
    |> module.root.add(type_to_surql.generate(name, fields, ""))
    |> module.root.add(table_spec.generate(config, name))

  Ok(module)
}

// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //
//                                            Select                                             //
// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //

fn do_select_node(
  config: common.Configuration,
  node: node.Node,
  tables: dict.Dict(String, extractor.TableInfo),
) -> Result(module.Module, String) {
  let assert node.Select(only:, fields:, table:, where:, limit:, ..) = node
  use table_info <- result.try(
    dict.get(tables, table)
    |> result.replace_error("Unknown table for select: " <> table),
  )

  let path =
    result.unwrap(string.split_once(table_info.path, "src/"), #("", "")).1
  let path = string.split(path, "/")
  let namespace = list.last(path) |> result.unwrap("")

  let module = case fields {
    [node.SelectField(field: node.All, ..)] -> {
      let module =
        module.root.create()
        |> module.root.add(module.section_comment("Query result"))
        |> module.root.add(
          module.const_definition.create(
            "QueryResult",
            module.binop.access(
              module.identifier.create(namespace),
              module.identifier.create(id_case.string_to_pascal_case(table)),
            )
              |> module.add_import(["#TABLE:" <> namespace]),
          )
          |> module.const_definition.public()
          |> module.const_definition.as_type(),
        )
        |> module.root.add(
          module.const_definition.create(
            "to_json",
            module.binop.access(
              module.identifier.create(namespace),
              module.identifier.create("to_json"),
            )
              |> module.add_import(["#TABLE:" <> namespace]),
          )
          |> module.const_definition.public(),
        )

      let module = case config.offstage {
        True ->
          module
          |> module.root.add(
            module.const_definition.create(
              "serializer",
              module.binop.access(
                module.identifier.create(namespace),
                module.identifier.create("serializer"),
              )
                |> module.add_import(["#TABLE:" <> namespace]),
            )
            |> module.const_definition.public(),
          )
        False ->
          module
          |> module.root.add(
            module.const_definition.create(
              "decoder",
              module.binop.access(
                module.identifier.create(namespace),
                module.identifier.create("decoder"),
              )
                |> module.add_import(["#TABLE:" <> namespace]),
            )
            |> module.const_definition.public(),
          )
      }

      module
    }
    _ -> {
      let results =
        list.filter_map(fields, fn(field) {
          use res <- result.try(resolve_table_fields(
            tables,
            table_info,
            field.field,
          ))

          Ok(
            ResolveTableFieldsResult(
              ..res,
              field: extractor.TableField(
                ..res.field,
                name: field.alias |> option.unwrap(res.field.name),
              ),
            ),
          )
        })

      let fields = list.map(results, fn(res) { res.field })

      let module =
        list.fold(fields, module.root.create(), fn(module, field) {
          case field.object_fields {
            [] -> module
            fields -> {
              module
              |> module.root.add(type_definition.generate(
                id_case.string_to_pascal_case(field.name),
                fields,
              ))
              |> module.root.add(type_decoder.generate(
                config,
                id_case.string_to_pascal_case(field.name),
                fields,
                "",
              ))
              |> module.root.add(type_to_json.generate(
                config,
                field.name,
                fields,
                "",
              ))
            }
          }
        })

      let module =
        module
        |> module.root.add(module.section_comment("Query result"))
        |> module.root.add(type_definition.generate("QueryResult", fields))
        |> module.root.add(type_decoder.generate(
          config,
          "QueryResult",
          fields,
          "",
        ))
        |> module.root.add(type_to_json.generate(
          config,
          "QueryResult",
          fields,
          "",
        ))

      module
    }
  }

  let parameters =
    list.filter_map(
      list.filter_map(
        [
          option.to_result(where, Nil)
            |> result.map(pair.new(_, Ok(surreal_type.Bool))),
          option.to_result(limit, Nil)
            |> result.map(pair.new(_, Ok(surreal_type.Int))),
        ],
        function.identity,
      ),
      fn(item) {
        extract_parameters(item.0, item.1, table_info, tables, namespace)
      },
    )
    |> list.flatten()
    |> complete_parameter_extraction()

  let module =
    module
    |> module.root.add(parameters_builder.generate(parameters))

  let module = case config.service {
    True ->
      module.root.add(
        module,
        query_builder.generate(
          parameters,
          "QueryResult",
          option.Some(namespace),
          query_builder.Read,
          only: only,
        ),
      )
    False -> module
  }

  Ok(module)
}

// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //
//                                            Update                                             //
// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //

fn do_update_node(
  config: common.Configuration,
  node: node.Node,
  tables: dict.Dict(String, extractor.TableInfo),
) -> Result(module.Module, String) {
  let assert node.Update(only:, target:, set:, where:) = node

  use table_info <- result.try(
    dict.get(tables, target)
    |> result.map_error(fn(_) { "Unknown table for update: " <> target }),
  )

  let path =
    result.unwrap(string.split_once(table_info.path, "src/"), #("", "")).1
  let path = string.split(path, "/")
  let namespace = list.last(path) |> result.unwrap("")

  let module =
    module.root.create()
    |> module.root.add(
      module.const_definition.create(
        "QueryResult",
        module.binop.access(
          module.identifier.create(namespace),
          module_common.type_identifier(target),
        )
          |> module.add_import(["#TABLE:" <> namespace]),
      )
      |> module.const_definition.public()
      |> module.const_definition.as_type(),
    )

  let module =
    module
    |> module.root.add(case config.offstage {
      True ->
        module.const_definition.create(
          "serializer",
          module.binop.access(
            module.identifier.create(namespace),
            module.identifier.create("serializer"),
          )
            |> module.add_import(["#TABLE:" <> namespace]),
        )
        |> module.const_definition.public()
      False ->
        module.const_definition.create(
          "decoder",
          module.binop.access(
            module.identifier.create(namespace),
            module.identifier.create("decoder"),
          )
            |> module.add_import(["#TABLE:" <> namespace]),
        )
        |> module.const_definition.public()
    })

  let module =
    module
    |> module.root.add(
      module.const_definition.create(
        "to_json",
        module.binop.access(
          module.identifier.create(namespace),
          module.identifier.create("to_json"),
        )
          |> module.add_import(["#TABLE:" <> namespace]),
      )
      |> module.const_definition.public(),
    )

  let parameters =
    list.filter_map(
      case where {
        option.Some(item) ->
          list.append(set |> list.map(fn(item) { pair.new(item, Error(Nil)) }), [
            #(item, Ok(surreal_type.Bool)),
          ])
        _ ->
          set
          |> list.map(fn(item) { pair.new(item, Error(Nil)) })
      },
      fn(item) {
        extract_parameters(item.0, item.1, table_info, tables, namespace)
      },
    )
    |> list.flatten()
    |> complete_parameter_extraction()

  let module =
    module
    |> module.root.add(parameters_builder.generate(parameters))

  let module = case config.service {
    True ->
      module.root.add(
        module,
        query_builder.generate(
          parameters,
          "QueryResult",
          option.Some(namespace),
          query_builder.Update,
          only: only,
        ),
      )
    False -> module
  }

  Ok(module)
}

// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //
//                                            Create                                             //
// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //

fn do_create_node(
  config: common.Configuration,
  node: node.Node,
  tables: dict.Dict(String, extractor.TableInfo),
) -> Result(module.Module, String) {
  let assert node.Create(only:, target:, set:) = node
  use table_info <- result.try(
    dict.get(tables, target)
    |> result.map_error(fn(_) { "Unknown table for create: " <> target }),
  )

  let path =
    result.unwrap(string.split_once(table_info.path, "src/"), #("", "")).1
  let path = string.split(path, "/")
  let namespace = list.last(path) |> result.unwrap("")

  let module =
    module.root.create()
    |> module.root.add(
      module.const_definition.create(
        "QueryResult",
        module.binop.access(
          module.identifier.create(namespace),
          module_common.type_identifier(target),
        )
          |> module.add_import(["#TABLE:" <> namespace]),
      )
      |> module.const_definition.public()
      |> module.const_definition.as_type(),
    )

  let module =
    module
    |> module.root.add(case config.offstage {
      True ->
        module.const_definition.create(
          "serializer",
          module.binop.access(
            module.identifier.create(namespace),
            module.identifier.create("serializer"),
          )
            |> module.add_import(["#TABLE:" <> namespace]),
        )
        |> module.const_definition.public()
      False ->
        module.const_definition.create(
          "decoder",
          module.binop.access(
            module.identifier.create(namespace),
            module.identifier.create("decoder"),
          )
            |> module.add_import(["#TABLE:" <> namespace]),
        )
        |> module.const_definition.public()
    })

  let module =
    module
    |> module.root.add(
      module.const_definition.create(
        "to_json",
        module.binop.access(
          module.identifier.create(namespace),
          module.identifier.create("to_json"),
        )
          |> module.add_import(["#TABLE:" <> namespace]),
      )
      |> module.const_definition.public(),
    )

  let parameters =
    list.filter_map(
      list.map(set, fn(item) { pair.new(item, Error(Nil)) }),
      fn(item) {
        extract_parameters(item.0, item.1, table_info, tables, namespace)
      },
    )
    |> list.flatten()
    |> complete_parameter_extraction()

  let module =
    module
    |> module.root.add(parameters_builder.generate(parameters))

  let module = case config.service {
    True ->
      module.root.add(
        module,
        query_builder.generate(
          parameters,
          "QueryResult",
          option.Some(namespace),
          query_builder.Create,
          only: only,
        ),
      )
    False -> module
  }

  Ok(module)
}

// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //
//                                            Delete                                             //
// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //

fn do_delete_node(
  config: common.Configuration,
  node: node.Node,
  tables: dict.Dict(String, extractor.TableInfo),
) -> Result(module.Module, String) {
  let assert node.Delete(only:, target:, where:) = node

  case target {
    node.BinaryOperator(
      lhs: node.BinaryOperator(
        lhs: from,
        operator: node.RelationTo,
        rhs: node.Identifier(name),
      ),
      operator: node.RelationTo,
      rhs: to,
    ) -> {
      use table_info <- result.try(
        dict.get(tables, name)
        |> result.replace_error("Unknown table for update: " <> name),
      )

      let path =
        result.unwrap(string.split_once(table_info.path, "src/"), #("", "")).1
      let path = string.split(path, "/")
      let namespace = list.last(path) |> result.unwrap("")

      let module =
        module.root.create()
        |> module.root.add(
          module.const_definition.create("QueryResult", module.literal.nil)
          |> module.const_definition.as_type()
          |> module.const_definition.public(),
        )
        |> module.root.add(
          module.const_definition.create(
            "to_json",
            module.binop.access(
              module.identifier.create("json"),
              module.identifier.create("null"),
            ),
          )
          |> module.const_definition.public(),
        )
        |> module.add_import(["gleam", "json"])

      let module = case config.offstage {
        True ->
          module
          |> module.root.add(
            module.function_definition.create()
            |> module.function_definition.public()
            |> module.function_definition.with_name("serializer")
            |> module.function_definition.add(
              module.function_call.create(module.binop.access(
                module.identifier.create("serialize"),
                module.identifier.create("null"),
              )),
            ),
          )
          |> module.add_import(["pont", "serialize"])
        False ->
          module
          |> module.root.add(
            module.function_definition.create()
            |> module.function_definition.public()
            |> module.function_definition.with_name("decoder")
            |> module.function_definition.add(
              module.function_call.create(module.binop.access(
                module.identifier.create("decode"),
                module.identifier.create("success"),
              ))
              |> module.function_call.add(module.literal.nil),
            ),
          )
          |> module.add_import(["gleam", "dynamic", "decode"])
      }

      let in =
        table_info.fields
        |> list.find(fn(f) { f.name == "in" })
        |> result.map(fn(f) {
          case f.type_ {
            surreal_type.Record(record) ->
              case string.contains(record, ".") {
                True ->
                  extractor.TableField(
                    ..f,
                    type_: surreal_type.Identifier(record),
                  )
                _ -> {
                  dict.get(tables, string.lowercase(record))
                  |> result.map(fn(info) {
                    extractor.TableField(
                      ..f,
                      type_: surreal_type.Identifier(
                        id_case.namespace_of(info.path)
                        <> "."
                        <> id_case.to_pascal_case(info.name).value,
                      ),
                    )
                  })
                  |> result.unwrap(f)
                }
              }
            _ -> f
          }
        })
        |> result.unwrap(extractor.TableField(
          dependencies: [],
          name: "in",
          type_: surreal_type.Record("Nil"),
          linked_enum: option.None,
          object_fields: [],
          raw_string: "__IGNORE__",
        ))

      let out =
        table_info.fields
        |> list.find(fn(f) { f.name == "out" })
        |> result.map(fn(f) {
          case f.type_ {
            surreal_type.Record(record) ->
              case string.contains(record, ".") {
                True ->
                  extractor.TableField(
                    ..f,
                    type_: surreal_type.Identifier(record),
                  )
                _ -> {
                  dict.get(tables, string.lowercase(record))
                  |> result.map(fn(info) {
                    extractor.TableField(
                      ..f,
                      type_: surreal_type.Identifier(
                        id_case.namespace_of(info.path)
                        <> "."
                        <> id_case.to_pascal_case(info.name).value,
                      ),
                    )
                  })
                  |> result.unwrap(f)
                }
              }
            _ -> f
          }
        })
        |> result.unwrap(extractor.TableField(
          dependencies: [],
          name: "out",
          type_: surreal_type.Record("Nil"),
          linked_enum: option.None,
          object_fields: [],
          raw_string: "__IGNORE__",
        ))

      let parameters =
        list.filter_map(
          [#(from, Ok(in.type_)), #(to, Ok(out.type_))]
            |> list.append(case where {
              option.Some(item) -> [#(item, Ok(surreal_type.Bool))]
              _ -> []
            }),
          fn(item) {
            extract_parameters(item.0, item.1, table_info, tables, namespace)
          },
        )
        |> list.flatten()
        |> complete_parameter_extraction()

      let module =
        module
        |> module.root.add(parameters_builder.generate(parameters))

      let module = case config.service {
        True ->
          module.root.add(
            module,
            query_builder.generate(
              parameters,
              "QueryResult",
              option.Some(namespace),
              query_builder.Delete,
              only: only,
            ),
          )
        False -> module
      }

      Ok(module)
    }
    node.BinaryOperator(
      lhs: from,
      operator: node.RelationTo,
      rhs: node.Identifier(name),
    ) -> {
      use table_info <- result.try(
        dict.get(tables, name)
        |> result.replace_error("Unknown table for update: " <> name),
      )

      let path =
        result.unwrap(string.split_once(table_info.path, "src/"), #("", "")).1
      let path = string.split(path, "/")
      let namespace = list.last(path) |> result.unwrap("")

      let module =
        module.root.create()
        |> module.root.add(
          module.const_definition.create("QueryResult", module.literal.nil)
          |> module.const_definition.as_type()
          |> module.const_definition.public(),
        )
        |> module.root.add(
          module.const_definition.create(
            "to_json",
            module.binop.access(
              module.identifier.create("json"),
              module.identifier.create("null"),
            ),
          )
          |> module.const_definition.public(),
        )
        |> module.add_import(["gleam", "json"])

      let module = case config.offstage {
        True ->
          module
          |> module.root.add(
            module.function_definition.create()
            |> module.function_definition.public()
            |> module.function_definition.with_name("serializer")
            |> module.function_definition.add(
              module.function_call.create(module.binop.access(
                module.identifier.create("serialize"),
                module.identifier.create("null"),
              )),
            ),
          )
          |> module.add_import(["pont", "serialize"])
        False ->
          module
          |> module.root.add(
            module.function_definition.create()
            |> module.function_definition.public()
            |> module.function_definition.with_name("decoder")
            |> module.function_definition.add(
              module.function_call.create(module.binop.access(
                module.identifier.create("decode"),
                module.identifier.create("success"),
              ))
              |> module.function_call.add(module.literal.nil),
            ),
          )
          |> module.add_import(["gleam", "dynamic", "decode"])
      }

      let in =
        table_info.fields
        |> list.find(fn(f) { f.name == "in" })
        |> result.map(fn(f) {
          case f.type_ {
            surreal_type.Record(record) ->
              case string.contains(record, ".") {
                True ->
                  extractor.TableField(
                    ..f,
                    type_: surreal_type.Identifier(record),
                  )
                _ -> {
                  dict.get(tables, string.lowercase(record))
                  |> result.map(fn(info) {
                    extractor.TableField(
                      ..f,
                      type_: surreal_type.Identifier(
                        id_case.namespace_of(info.path)
                        <> "."
                        <> id_case.to_pascal_case(info.name).value,
                      ),
                    )
                  })
                  |> result.unwrap(f)
                }
              }
            _ -> f
          }
        })
        |> result.unwrap(extractor.TableField(
          dependencies: [],
          name: "in",
          type_: surreal_type.Record("Nil"),
          linked_enum: option.None,
          object_fields: [],
          raw_string: "__IGNORE__",
        ))

      let parameters =
        list.filter_map(
          [#(from, Ok(in.type_))]
            |> list.append(case where {
              option.Some(item) -> [#(item, Ok(surreal_type.Bool))]
              _ -> []
            }),
          fn(item) {
            extract_parameters(item.0, item.1, table_info, tables, namespace)
          },
        )
        |> list.flatten()
        |> complete_parameter_extraction()

      let module =
        module
        |> module.root.add(parameters_builder.generate(parameters))

      let module = case config.service {
        True ->
          module.root.add(
            module,
            query_builder.generate(
              parameters,
              "QueryResult",
              option.Some(namespace),
              query_builder.Delete,
              only: only,
            ),
          )
        False -> module
      }

      Ok(module)
    }
    node.BinaryOperator(
      lhs: to,
      operator: node.RelationFrom,
      rhs: node.Identifier(name),
    ) -> {
      use table_info <- result.try(
        dict.get(tables, name)
        |> result.replace_error("Unknown table for update: " <> name),
      )

      let path =
        result.unwrap(string.split_once(table_info.path, "src/"), #("", "")).1
      let path = string.split(path, "/")
      let namespace = list.last(path) |> result.unwrap("")

      let module =
        module.root.create()
        |> module.root.add(
          module.const_definition.create("QueryResult", module.literal.nil)
          |> module.const_definition.as_type()
          |> module.const_definition.public(),
        )
        |> module.root.add(
          module.const_definition.create(
            "to_json",
            module.binop.access(
              module.identifier.create("json"),
              module.identifier.create("null"),
            ),
          )
          |> module.const_definition.public(),
        )
        |> module.add_import(["gleam", "json"])

      let module = case config.offstage {
        True ->
          module
          |> module.root.add(
            module.function_definition.create()
            |> module.function_definition.public()
            |> module.function_definition.with_name("serializer")
            |> module.function_definition.add(
              module.function_call.create(module.binop.access(
                module.identifier.create("serialize"),
                module.identifier.create("null"),
              )),
            ),
          )
          |> module.add_import(["pont", "serialize"])
        False ->
          module
          |> module.root.add(
            module.function_definition.create()
            |> module.function_definition.public()
            |> module.function_definition.with_name("decoder")
            |> module.function_definition.add(
              module.function_call.create(module.binop.access(
                module.identifier.create("decode"),
                module.identifier.create("success"),
              ))
              |> module.function_call.add(module.literal.nil),
            ),
          )
          |> module.add_import(["gleam", "dynamic", "decode"])
      }

      let out =
        table_info.fields
        |> list.find(fn(f) { f.name == "out" })
        |> result.map(fn(f) {
          case f.type_ {
            surreal_type.Record(record) ->
              case string.contains(record, ".") {
                True ->
                  extractor.TableField(
                    ..f,
                    type_: surreal_type.Identifier(record),
                  )
                _ -> {
                  dict.get(tables, string.lowercase(record))
                  |> result.map(fn(info) {
                    extractor.TableField(
                      ..f,
                      type_: surreal_type.Identifier(
                        id_case.namespace_of(info.path)
                        <> "."
                        <> id_case.to_pascal_case(info.name).value,
                      ),
                    )
                  })
                  |> result.unwrap(f)
                }
              }
            _ -> f
          }
        })
        |> result.unwrap(extractor.TableField(
          dependencies: [],
          name: "out",
          type_: surreal_type.Record("Nil"),
          linked_enum: option.None,
          object_fields: [],
          raw_string: "__IGNORE__",
        ))

      let parameters =
        list.filter_map(
          [#(to, Ok(out.type_))]
            |> list.append(case where {
              option.Some(item) -> [#(item, Ok(surreal_type.Bool))]
              _ -> []
            }),
          fn(item) {
            extract_parameters(item.0, item.1, table_info, tables, namespace)
          },
        )
        |> list.flatten()
        |> complete_parameter_extraction()

      let module =
        module
        |> module.root.add(parameters_builder.generate(parameters))

      let module = case config.service {
        True ->
          module.root.add(
            module,
            query_builder.generate(
              parameters,
              "QueryResult",
              option.Some(namespace),
              query_builder.Delete,
              only: only,
            ),
          )
        False -> module
      }

      Ok(module)
    }
    node.Identifier(target) -> {
      use table_info <- result.try(
        dict.get(tables, target)
        |> result.map_error(fn(_) { "Unknown table for create: " <> target }),
      )

      let path =
        result.unwrap(string.split_once(table_info.path, "src/"), #("", "")).1
      let path = string.split(path, "/")
      let namespace = list.last(path) |> result.unwrap("")

      let module =
        module.root.create()
        |> module.root.add(
          module.const_definition.create("QueryResult", module.literal.nil)
          |> module.const_definition.as_type()
          |> module.const_definition.public(),
        )
        |> module.root.add(
          module.const_definition.create(
            "to_json",
            module.binop.access(
              module.identifier.create("json"),
              module.identifier.create("null"),
            ),
          )
          |> module.const_definition.public(),
        )
        |> module.add_import(["gleam", "json"])

      let module = case config.offstage {
        True ->
          module
          |> module.root.add(
            module.function_definition.create()
            |> module.function_definition.public()
            |> module.function_definition.with_name("serializer")
            |> module.function_definition.add(
              module.function_call.create(module.binop.access(
                module.identifier.create("serialize"),
                module.identifier.create("null"),
              )),
            ),
          )
          |> module.add_import(["pont", "serialize"])
        False ->
          module
          |> module.root.add(
            module.function_definition.create()
            |> module.function_definition.public()
            |> module.function_definition.with_name("decoder")
            |> module.function_definition.add(
              module.function_call.create(module.binop.access(
                module.identifier.create("decode"),
                module.identifier.create("success"),
              ))
              |> module.function_call.add(module.literal.nil),
            ),
          )
          |> module.add_import(["gleam", "dynamic", "decode"])
      }

      let parameters =
        list.filter_map(
          case where {
            option.Some(item) -> [#(item, Ok(surreal_type.Bool))]
            _ -> []
          },
          fn(item) {
            extract_parameters(item.0, item.1, table_info, tables, namespace)
          },
        )
        |> list.flatten()
        |> complete_parameter_extraction()

      let module =
        module
        |> module.root.add(parameters_builder.generate(parameters))

      let module = case config.service {
        True ->
          module.root.add(
            module,
            query_builder.generate(
              parameters,
              "QueryResult",
              option.Some(namespace),
              query_builder.Delete,
              only: only,
            ),
          )
        False -> module
      }

      Ok(module)
    }
    _ -> {
      io.println(
        "Warning: unsupported delete target: " <> node.to_string(target),
      )
      Ok(module.root.create())
    }
  }
}

// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //
//                                            Relate                                             //
// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //

fn do_relate_node(
  config: common.Configuration,
  node: node.Node,
  tables: dict.Dict(String, extractor.TableInfo),
) -> Result(module.Module, String) {
  let assert node.Relate(table:, from:, to:, set:) = node

  use table_info <- result.try(
    dict.get(tables, table)
    |> result.replace_error("Unknown table for update: " <> table),
  )

  let path =
    result.unwrap(string.split_once(table_info.path, "src/"), #("", "")).1
  let path = string.split(path, "/")
  let namespace = list.last(path) |> result.unwrap("")

  let module =
    module.root.create()
    |> module.root.add(
      module.const_definition.create(
        "QueryResult",
        module.binop.access(
          module.identifier.create(namespace),
          module_common.type_identifier(table),
        )
          |> module.add_import(["#TABLE:" <> namespace]),
      )
      |> module.const_definition.public()
      |> module.const_definition.as_type(),
    )

  let module =
    module
    |> module.root.add(case config.offstage {
      True ->
        module.const_definition.create(
          "serializer",
          module.binop.access(
            module.identifier.create(namespace),
            module.identifier.create("serializer"),
          ),
        )
        |> module.const_definition.public()
      False ->
        module.const_definition.create(
          "decoder",
          module.binop.access(
            module.identifier.create(namespace),
            module.identifier.create("decoder"),
          ),
        )
        |> module.const_definition.public()
    })

  let module =
    module
    |> module.root.add(
      module.const_definition.create(
        "to_json",
        module.binop.access(
          module.identifier.create(namespace),
          module.identifier.create("to_json"),
        ),
      )
      |> module.const_definition.public(),
    )

  let in =
    table_info.fields
    |> list.find(fn(f) { f.name == "in" })
    |> result.map(fn(f) {
      case f.type_ {
        surreal_type.Record(record) ->
          case string.contains(record, ".") {
            True -> f
            _ -> {
              dict.get(tables, string.lowercase(record))
              |> result.map(fn(info) {
                extractor.TableField(
                  ..f,
                  type_: surreal_type.Identifier(
                    id_case.namespace_of(info.path)
                    <> "."
                    <> id_case.to_pascal_case(info.name).value,
                  ),
                )
              })
              |> result.unwrap(f)
            }
          }
        _ -> f
      }
    })
    |> result.unwrap(extractor.TableField(
      dependencies: [],
      name: "in",
      type_: surreal_type.Record("Nil"),
      linked_enum: option.None,
      object_fields: [],
      raw_string: "__IGNORE__",
    ))
  let out =
    table_info.fields
    |> list.find(fn(f) { f.name == "out" })
    |> result.map(fn(f) {
      case f.type_ {
        surreal_type.Record(record) ->
          case string.contains(record, ".") {
            True -> f
            _ -> {
              dict.get(tables, string.lowercase(record))
              |> result.map(fn(info) {
                extractor.TableField(
                  ..f,
                  type_: surreal_type.Identifier(
                    id_case.namespace_of(info.path)
                    <> "."
                    <> id_case.to_pascal_case(info.name).value,
                  ),
                )
              })
              |> result.unwrap(f)
            }
          }
        _ -> f
      }
    })
    |> result.unwrap(extractor.TableField(
      dependencies: [],
      name: "out",
      type_: surreal_type.Record("Nil"),
      linked_enum: option.None,
      object_fields: [],
      raw_string: "__IGNORE__",
    ))

  let parameters =
    list.filter_map(
      list.append(set |> list.map(pair.new(_, Error(Nil))), [
        #(from, Ok(in.type_)),
        #(to, Ok(out.type_)),
      ]),
      fn(item) {
        extract_parameters(item.0, item.1, table_info, tables, namespace)
      },
    )
    |> list.flatten()
    |> complete_parameter_extraction()

  let module =
    module
    |> module.root.add(parameters_builder.generate(parameters))

  let module = case config.service {
    True ->
      module.root.add(
        module,
        query_builder.generate(
          parameters,
          "QueryResult",
          option.Some(namespace),
          query_builder.Create,
          only: False,
        ),
      )
    False -> module
  }

  Ok(module)
}

// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //
//                                             Node                                              //
// ––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––––– //

fn do_node(
  config: common.Configuration,
  node: node.Node,
  tables: dict.Dict(String, extractor.TableInfo),
) -> Result(module.Module, String) {
  case node {
    node.DefineTable(type_: node.NormalTable, ..) -> {
      do_define_normal_table_node(config, node, tables)
    }
    node.DefineTable(type_: node.RelationTable(..), ..) -> {
      do_define_relation_table_node(config, node, tables)
    }
    node.Select(..) -> {
      do_select_node(config, node, tables)
    }
    node.Update(..) -> {
      do_update_node(config, node, tables)
    }
    node.Create(..) -> {
      do_create_node(config, node, tables)
    }
    node.Delete(..) -> {
      do_delete_node(config, node, tables)
    }
    node.Relate(..) -> {
      do_relate_node(config, node, tables)
    }
    _ -> Ok(module.root.create())
  }
}

pub fn process_delegated_table(
  result: extractor.ExtractorResult,
) -> extractor.ExtractorResult {
  extractor.ExtractorResult(
    ..result,
    tables: process_delegated_table_internal(result.tables),
  )
}

fn process_delegated_table_internal(
  tables: dict.Dict(String, extractor.TableInfo),
) -> dict.Dict(String, extractor.TableInfo) {
  tables
  |> dict.map_values(fn(name, info) {
    case info.delegated {
      option.Some(node.Select(fields:, table:, ..)) ->
        {
          use table_info <- result.try(
            dict.get(tables, table)
            |> result.map_error(fn(_) { "Unknown table for select: " <> table }),
          )

          let table_fields =
            list.filter_map(fields, fn(field) {
              case field.field {
                node.Identifier("id") ->
                  list.find(table_info.fields, fn(f) { f.name == "id" })
                  |> result.map(fn(f) {
                    extractor.TableField(
                      dependencies: [
                        string.remove_prefix(info.path, "./src/"),
                      ],
                      name: field.alias |> option.unwrap("id"),
                      // The id identifies the delegated table itself, not its target
                      type_: case f.type_ {
                        surreal_type.Identifier(_) ->
                          surreal_type.Identifier(id_case.string_to_pascal_case(
                            name,
                          ))
                        _ -> f.type_
                      },
                      linked_enum: f.linked_enum,
                      object_fields: f.object_fields,
                      raw_string: "__IGNORE__",
                    )
                  })
                node.Identifier(name) ->
                  list.find(table_info.fields, fn(f) { f.name == name })
                  |> result.map(fn(f) {
                    let assert Ok(prefix) =
                      string.split(table_info.path, "/") |> list.last()
                    extractor.TableField(
                      dependencies: f.dependencies,
                      name: field.alias |> option.unwrap(name),
                      type_: f.type_,
                      linked_enum: f.linked_enum
                        |> option.map(fn(enum) { prefix <> "." <> enum }),
                      object_fields: f.object_fields,
                      raw_string: "__IGNORE__",
                    )
                  })
                node.WrappedNode(node.If(_, then_:, else_:, ..)) ->
                  case then_, else_ {
                    node.None, node.Identifier(name)
                    | node.Identifier(name), node.None
                    -> {
                      list.find(table_info.fields, fn(f) { f.name == name })
                      |> result.map(fn(f) {
                        let assert Ok(prefix) =
                          string.split(table_info.path, "/") |> list.last()
                        extractor.TableField(
                          dependencies: f.dependencies,
                          name: field.alias |> option.unwrap(name),
                          type_: case f.type_ {
                            surreal_type.Option(_) -> f.type_
                            _ -> surreal_type.Option(f.type_)
                          },
                          linked_enum: f.linked_enum
                            |> option.map(fn(enum) { prefix <> "." <> enum }),
                          object_fields: f.object_fields,
                          raw_string: "__IGNORE__",
                        )
                      })
                    }
                    _, _ -> Error(Nil)
                  }
                _ -> Error(Nil)
              }
            })

          Ok(extractor.TableInfo(
            name: info.name,
            path: info.path,
            type_: info.type_,
            fields: list.append(info.fields, table_fields),
            enums: info.enums,
            delegated: option.None,
            raw_string: info.raw_string,
          ))
        }
        |> result.unwrap(info)
      _ -> info
    }
  })
}

pub fn generate_file(
  config: common.Configuration,
  raw: String,
  ast: List(node.Node),
  tables: dict.Dict(String, extractor.TableInfo),
) -> Result(String, String) {
  use generated <- result.try(list.try_map(ast, do_node(config, _, tables)))

  let module =
    module.root.create()
    |> list.fold(generated, _, module.root.add)

  // Generate the query constant
  let module =
    module
    |> module.root.add(module.section_comment("Raw query"))
    |> module.root.add(
      module.const_definition.create(
        "query_string",
        string.split(string.replace(raw, "\"", "\\\""), "\n")
          |> list.map(fn(line) { module.literal.string(line <> "\\n") })
          |> list.reduce(module.binop.string_concat)
          |> result.unwrap(module.literal.string("")),
      )
      |> module.const_definition.public(),
    )
    |> module.root.add(
      module.const_definition.create(
        "query_node",
        module.literal.list(list.map(ast, node.to_module)),
      )
      |> module.const_definition.public(),
    )

  // Post process imports
  let imports =
    module.imports
    |> list.filter_map(fn(import_) {
      case import_.path {
        ["#TABLE:" <> _] -> Error(Nil)
        _ -> Ok(import_)
      }
    })
  let module =
    module.Module(..module, imports: imports)
    |> list.fold(module.imports, _, fn(module, import_) {
      case import_.path {
        ["#TABLE:" <> rest] -> {
          let entry =
            dict.values(tables)
            |> list.find(fn(info) { info.path |> string.ends_with(rest) })
          case entry {
            Ok(table_info) ->
              module.add_import(
                module,
                table_info.path
                  |> string.remove_prefix("./src/")
                  |> string.split("/"),
              )
            Error(_) -> {
              io.println(
                "Warning: Could not resolve table `"
                <> rest
                <> "`, should have been one of: "
                <> string.join(dict.keys(tables), ", "),
              )
              module
            }
          }
        }
        _ -> module
      }
    })

  let content = module.to_string(module)

  Ok(content)
}
