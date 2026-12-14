# AtomicGraph

Motor reactivo en C++20 con **ABI en C puro** (`include/atomicgraph/atg_c.h`) y **adaptador Swift** (`bindings/swift/`, módulo `AtomicGraph`), diseñado para ofrecer paridad funcional con `AttributeGraph` de Apple y ser portable a cualquier lenguaje con FFI en C (Swift, Kotlin, Rust, Python, C#, etc.).

Repositorio: [github.com/erhusoft/AtomicGraph](https://github.com/erhusoft/AtomicGraph)

## Construcción y comprobación

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Debug
cmake --build build -j 4
ctest --test-dir build --output-on-failure
cmake -S . -B build-asan -DATG_SANITIZER=address
cmake --build build-asan -j 4
ctest --test-dir build-asan --output-on-failure
cmake -S . -B build-ubsan -DATG_SANITIZER=undefined
cmake --build build-ubsan -j 4
ctest --test-dir build-ubsan --output-on-failure
cmake -S . -B build-release -DCMAKE_BUILD_TYPE=Release
cmake --build build-release -j 4
ctest --test-dir build-release --output-on-failure
./build-release/atg_bench
```

`python3 tests/verify.py final` ejecuta las tres configuraciones y guarda los
comandos y su salida completa en `build/evidence/final.log`,
`build-asan/evidence/final.log` y `build-ubsan/evidence/final.log`.
UBSan se configura sin recuperación: un diagnóstico falla la prueba.
CMake no estaba instalado; se instaló con `brew install cmake`.

## Uso y propiedad

```cpp
#include "src/engine/rules/context.h"

atg::Graph graph;
auto source = graph.input<int>(graph.root(), 2);
auto doubled = graph.rule<int>(graph.root(), [source](atg::Context& c) -> atg::RuleTask {
    co_return (co_await c.read(source)) * 2;
});
auto result = graph.value(doubled);
graph.set(source, 3);
result = graph.value(doubled);
```

Todo el motor vive en `atg`. El grafo posee nodos, cuerpos, valores y subgrafos.
Los handles no poseen el grafo. Sus identidades contienen índice de 32 bits,
etiqueta de grafo de 16 y generación de 16. No se reciclan etiquetas; un slot
agota sus generaciones y se retira. Un handle obsoleto no nombra su reemplazo.
Esto difiere deliberadamente de los offsets públicos de 32 bits del origen.

Uso exclusivo desde un hilo, incluida la tabla de páginas compartida entre
grafos. No hay sincronización, actor, planificador ni soporte Windows.
Las capturas de los callables deben conservar explícitamente sus dependencias.
Los valores son copiables; la igualdad se declara mediante `operator==`.
No se porta el subsistema Comparison ni su reflexión o políticas Swift.

Cada lectura dentro de una regla usa `co_await c.read(attribute)`; con segundo
argumento `false` no registra dependencia. El callable se suspende y reanuda
sin repetirse y sin evaluación recursiva en la pila del sistema. `Graph::value`
es para lecturas externas. `stateful<T>` acepta valor inicial opcional;
`c.previous<T>()`, `c.hasChanged()` y `c.anyInputsChanged()` consultan el contexto.
`co_return atg::keepValue` conserva el valor y la versión. Los errores de uso
lanzan excepciones C++ en lugar de ejecutar precondiciones Swift.

Los layouts de reserva del cuerpo y valor son argumentos separados de
`input`, `rule` y `stateful`. Por defecto el cuerpo de un input es vacío,
el de una closure es `{16,8}` y el valor usa `sizeof(T), alignof(T)`.
Se pueden declarar tamaños lógicos diferentes a los objetos C++:
`graph.input<std::string>(owner, "text", {}, {16,8})`.
Un layout mayor de 128 bytes o con `boxed=true` reserva un puntero `{8,8}`.
No se inspeccionan closures ni estructuras por reflexión.

Las zonas modelan reservas y posiciones; los objetos C++ viven en almacenamiento
tipado independiente. Las páginas son de 512 bytes con cabecera de 24.
Un bloque de al menos 257 bytes que no cabe toma páginas laterales; si cabe
permanece en la página actual, como en el origen. Las laterales no sustituyen
la página actual. Solo se reciclan bloques de tamaño exacto y alineación válida.

`offset<S,T>` declara un campo almacenado de tipos trivialmente copiables;
el llamador garantiza que ese rango contiene un `T` válido. `slice` lee el
valor completo pero compara el rango declarado. Las proyecciones de tipos
no triviales se expresan con reglas y acceso tipado a sus campos.
Los indirectos mutables permiten redirección, reset y dependencia productora.
Se rechazan las escrituras a offsets e indirectos.

La caché es por subgrafo y tipo explícito. Reserva 280 bytes una vez y 40 por
tipo; mantiene edad y orden de aparcado, toma el más antiguo con edad ≥2 y
conserva identidad, valor, flags y capacidad de aristas durante su reutilización.
`cached` admite un `type_index` para distinguir tipos de regla con igual valor.
La invalidación y la actualización explícitas ejecutan pasadas de colección.
Las invalidaciones pedidas desde una regla esperan a `flushInvalidations`,
una actualización explícita, otra invalidación o el fin de un aplazamiento.
Los avisos ven todos los valores todavía vivos. Los lectores externos pierden
las aristas de orígenes liberados y conservan sus valores cacheados.

## Entrega por pasos

Los fallos se ejecutaron antes de implementar la API correspondiente; los
pasos posteriores ampliaron también pruebas y cabeceras comunes. Las salidas
completas de las fases verdes están en `build*/evidence/stepN.log`.
Los fallos iniciales y los de comportamiento se mostraron en la conversación.

| Paso | Estado | Fallo observado antes | Verde normal / ASan / UBSan | Filas del mapa añadidas, incluidas ampliaciones |
|---|---|---|---|---|
| 1. Base | hecho | `cmake: command not found` | 1/1, 1/1, 1/1 | 0; mapa inicialmente vacío |
| 2. Identidad | hecho | `identity/id.h file not found` | 2/2, 2/2, 2/2 | 1 |
| 3. Páginas | hecho | `pages/zone.h file not found` | 3/3, 3/3, 3/3 | 6 |
| 4. Subgrafos y nodos | hecho | `subgraphs/graph.h file not found` | 4/4, 4/4, 4/4 | 9 |
| 5. Reglas y evaluación | hecho | `rules/context.h file not found`; después `Rule returned wrong type` | 5/5, 5/5, 5/5 | 5 |
| 6. Invalidación y caché | hecho | API ausente; después fallos de avisos, desconexión y reutilización | 6/6, 6/6, 6/6 | 7 |
| 7. Offsets e indirectos | hecho | API ausente; después fallo de rango A→B→A y `Indirect source has no value` | 7/7, 7/7, 7/7 | 6 |
| Hito 1. Contadores, ValueState y handles | hecho | Brecha detectada en auditoría vs `SwiftAttributeGraph` | 14/14, 14/14, 14/14 | 5 |
| Hito 2. Contextos, scopes y combinadores | hecho | `GraphContext`, `Subgraph::current`, `SubgraphLease`, `External`/`Focus`/`Map` | 15/15, 15/15, 15/15 | 6 |
| Hito 3. Almacenamiento SoA y rendimiento | hecho | `NodeTable` slab+SoA, `NodeCache`/`Zone` `O(1)`, benchmarks `Release` | 15/15, 15/15, 15/15, 15/15 (`Release`) | 2 |
| Hito 4. Tracing, Tree, Debug y `///` docs | hecho | `Trace`/`ProfileSnapshot`, `TreeElement`, `description`/`dot`/`json`, docs `///` | 16/16, 16/16, 16/16, 16/16 (`Release`) | 5 |

### Benchmarks en `Release` (`-O3`, macOS arm64)

Mediana mediante `./build-release/atg_bench`:

| Workload | `AtomicGraph` C++20 |
|---|---:|
| `create-inputs-rules` | 15.49 ms |
| `fan-out` | 68.02 ms |
| `equal-write-cut` | 52.61 ms |
| `hot-chain` | 75.67 ms |
| `subgraph-churn` | 68.22 ms |
| `hot-read-input` | **44.99 ms (4.50 ns/lectura)** |
| `hot-read-rule` | **44.69 ms (4.47 ns/lectura)** |
| `fan-in` | **80.47 ms** |
| `diamond-layers` | 69.52 ms |
| `cold-read-moderate` | 2.34 ms |

## Paridad con Apple Native

- **25/25 CTest** en `Debug`, `Release`, `ASan` y `UBSan`.
- **0 / 21 000 diferencias** entre Apple Native y `AtomicGraph` C++ en la sonda diferencial de 7 fases.
- **15 / 15 trazas reales** con **0 problemas** (`11/15` en `SAME_SET` `0/0`; las 4 restantes corresponden a orden de `malloc` en heap en `navigation-2` y timing de cola diferida en `transition-1..3`).
- **10 / 10 pruebas Swift** pasando sobre el adaptador `AtomicGraph` (`bindings/swift/`).

## Uso de la ABI en C y bindings para otros lenguajes

La frontera pública para cualquier lenguaje está en [`include/atomicgraph/atg_c.h`](include/atomicgraph/atg_c.h) (C puro, sin tipos de C++ ni Swift).

### Conceptos clave de la ABI

1. **Handles opacos:** `atg_graph_t`, `atg_subgraph_t`, `atg_attr_t`, `atg_context_t` nunca exponen la estructura interna de nodos ni subgrafos.
2. **Descriptores de tipo (`atg_type_desc_t`):** cada tipo de valor se registra con `size`, `align`, callbacks `copy`, `destroy`, `compare` y el modo de comparación nativo (`0` bitwise, `1` indirect, `2` equatableUnlessPOD, `3` equatableAlways).
3. **Reglas:** se pasan como puntero a función junto con su `context` opaco y un callback `destroy` para liberar el contexto cuando el nodo muere.
4. **Propiedad explícita y errores:** toda memoria tiene dueño explícito y los errores se devuelven por código sin lanzar excepciones C++ a través de la frontera.

### Cómo crear bindings en otro lenguaje

1. Compila `AtomicGraph` con CMake (`cmake --build build-release`) y enlaza contra la biblioteca C resultante junto con `include/atomicgraph/atg_c.h`.
2. Envuelve `atg_type_desc_t` en tu lenguaje para describir cómo copiar, destruir y comparar valores nativos (por ejemplo, usando `bindings/swift/Sources/AtomicGraph/` como referencia).
3. Expón `Graph`, `Subgraph`, `Attribute`, `RuleContext` y `IndirectAttribute` mapeando sus llamadas directamente a las funciones `atg_*` de `include/atomicgraph/atg_c.h`.

Comandos de cada fase: `cmake -S . -B build`, `cmake --build build -j 4`,
seguido de `python3 tests/verify.py stepN`. Cada ejecución del script configura,
compila y ejecuta CTest en normal, ASan y UBSan, en ese orden.
Las ampliaciones de ciclo de vida pasaron 8/8 en las tres configuraciones;
la integración final contiene 13 ejecutables con varios escenarios cada uno.
La línea de salida final en cada configuración es `100% tests passed out of 13`.

Las pruebas adaptan escenarios de IdentityTests, ReusedAttributeIdentityTests,
EdgeVectorPageTests, CacheAndSidePageReservationTests, NativeBodyLayoutTests,
SubgraphTests, SubgraphDAGTests, SubgraphDirtyUpdateGateTests,
RuleTests, StatefulRuleTests, ColdChainDepthTests, ReadOptionsTests,
CancellationTests, InvalidateAllValuesTests, DeferredInvalidationDeliveryTests,
WriteDuringUpdateTests, NodeCacheAndUpdateCallbackTests, CacheRecyclingTests,
IndirectTests, OffsetAttributeTests, OffsetReservationSizeTests,
IndirectOutputEdgeReservationTests y OffsetIndirectEdgeCompareTests.
No se trasladan las sondas ni la frontera ABI de esas suites.
Se comprueban cadenas frías de 30 000 reglas, 10 000 indirectos y 20 000 subgrafos.

## Archivos y líneas

Recuentos del estado final; todos son nuevos respecto a la carpeta vacía.
`CMakeLists.txt` cambió en cada paso; las estructuras comunes y las pruebas de
integración se ampliaron durante los pasos 5–7. Los artefactos generados de
compilación están ignorados por git y no forman parte de los archivos mantenidos.

| Archivo | Paso de origen | Líneas finales |
|---|---|---:|
| `.gitignore` | 1 | 2 |
| `CMakeLists.txt` | 1 | 40 |
| `MAPA-NATIVO.md` | 1 | 36 |
| `README.md` | 1 | 210 |
| `src/engine/attributes/attribute.h` | 4 | 12 |
| `src/engine/attributes/edges.cpp` | 4 | 28 |
| `src/engine/attributes/node.h` | 4 | 40 |
| `src/engine/cache/access.h` | 6 | 31 |
| `src/engine/cache/collection.cpp` | 6 | 44 |
| `src/engine/cache/node_cache.h` | 6 | 72 |
| `src/engine/evaluation/update.cpp` | 5 | 121 |
| `src/engine/identity/id.h` | 2 | 29 |
| `src/engine/invalidation/invalidate.cpp` | 6 | 69 |
| `src/engine/invalidation/values.cpp` | 6 | 12 |
| `src/engine/offsets/access.h` | 7 | 57 |
| `src/engine/offsets/changes.cpp` | 7 | 19 |
| `src/engine/offsets/detach.cpp` | 7 | 22 |
| `src/engine/offsets/views.cpp` | 7 | 69 |
| `src/engine/pages/pool.h` | 3 | 21 |
| `src/engine/pages/zone.h` | 3 | 85 |
| `src/engine/rules/context.h` | 5 | 43 |
| `src/engine/rules/task.h` | 5 | 46 |
| `src/engine/subgraphs/flags.cpp` | 4 | 38 |
| `src/engine/subgraphs/graph.cpp` | 4 | 107 |
| `src/engine/subgraphs/graph.h` | 4 | 157 |
| `src/engine/subgraphs/subgraph.h` | 4 | 18 |
| `src/engine/subgraphs/traversal.cpp` | 4 | 55 |
| `tests/base.cpp` | 1 | 7 |
| `tests/cancellation.cpp` | 5 | 32 |
| `tests/check.h` | 2 | 12 |
| `tests/dependencies.cpp` | 5 | 64 |
| `tests/evaluation.cpp` | 5 | 68 |
| `tests/identity.cpp` | 2 | 17 |
| `tests/invalidation_cache.cpp` | 6 | 109 |
| `tests/lifecycle.cpp` | 6 | 68 |
| `tests/offsets.cpp` | 7 | 72 |
| `tests/pages.cpp` | 3 | 48 |
| `tests/ranges.cpp` | 7 | 40 |
| `tests/reservations.cpp` | 4 | 36 |
| `tests/subgraphs.cpp` | 4 | 44 |
| `tests/updates.cpp` | 4 | 39 |
| `tests/verify.py` | 1 | 25 |

## Árbol de carpetas

```text
AtomicGraph/
├── CMakeLists.txt
├── README.md
├── MAPA-NATIVO.md
├── include/atomicgraph/atg_c.h
├── src/
│   ├── c_abi/atg_c.cpp
│   └── engine/
│       ├── attributes/  cache/  debug/  evaluation/  identity/
│       ├── invalidation/  offsets/  pages/  rules/  storage/
│       └── subgraphs/  tracing/  tree/
├── bindings/swift/
├── tests/
└── probes/
```

## Límites de lo verificado

Se verificó en macOS arm64, Apple Clang, en configuraciones Debug, ASan, UBSan y Release (`-O3`),
con 25/25 suites pasando en cada configuración y 10/10 pruebas Swift.
La ABI en C está en `include/atomicgraph/atg_c.h`. Multihilo y
`Comparison`/reflexión Swift siguen fuera del alcance actual.
