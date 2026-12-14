| Símbolo nativo | Nuestro archivo y función (atg::) | Estado |
|---|---|---|
| AG::AttributeID | src/engine/identity/id.h — atg::Id | distinto: 64 bits (32 índice, 16 grafo, 16 generación) por requisito; el origen expone offsets de 32 bits |
| AG::data::zone::alloc_bytes | src/engine/pages/zone.h — atg::Zone::allocate | portado: páginas 512, cabecera 24 y slow path lateral desde 257 bytes |
| AG::data::zone::alloc_slow | src/engine/pages/zone.h — atg::Zone::allocate | portado: conserva la cola libre y agota la página actual al pasar a lateral |
| AG::data::zone::alloc_bytes_recycle | src/engine/pages/zone.h — atg::Zone::recycle | portado: tamaño exacto, alineación y bloque más reciente |
| AG::data::zone::realloc_bytes | src/engine/pages/zone.h — atg::Zone::reallocate | portado: crecimiento en sitio o traslado y devolución del bloque |
| AG::data::zone::_free_bytes | src/engine/pages/zone.h — atg::Zone::give | portado: redondeo a 4 y remanente mínimo de 8 |
| AG::Subgraph::Subgraph | src/engine/subgraphs/graph.cpp — atg::Graph::makeSubgraph | portado: propiedad de zona y contexto heredado |
| AG::Subgraph::add_child | src/engine/subgraphs/graph.cpp — atg::Graph::addChild | portado: DAG, padres múltiples y tags de dos bits |
| AG::Subgraph::remove_child | src/engine/subgraphs/graph.cpp — atg::Graph::removeChild | portado: swap-remove |
| AG::Graph::add_input | src/engine/attributes/edges.cpp — atg::Graph::recordRead | portado: entradas ordenadas por reserva y salidas en el origen |
| AG::vector<InputEdge>::reserve_slow | src/engine/attributes/edges.cpp — atg::Graph::recordRead | portado: capacidad inicial 2, doble, 5 bytes por entrada |
| AG::vector<OutputEdge>::reserve_slow | src/engine/attributes/edges.cpp — atg::Graph::recordRead | portado: capacidad inicial 2, doble, 4 bytes por salida |
| AG::Graph::value_ref | src/engine/subgraphs/graph.h — atg::Graph::value | portado: lectura perezosa con validación de identidad |
| AG::UpdateStack::update | src/engine/evaluation/update.cpp — atg::Graph::update | distinto: pila explícita y coroutines C++20 para suspender lecturas, sin anidar la pila del sistema |
| AG::Graph::mark_changed | src/engine/evaluation/update.cpp — atg::Graph::propagate | portado: propagación iterativa por salidas |
| AG::Graph::allocate_value | src/engine/evaluation/update.cpp — atg::Graph::commitValue | portado: reserva perezosa, versión y corte por igualdad explícita |
| AG::Subgraph::invalidate_now | src/engine/invalidation/invalidate.cpp — atg::Graph::invalidate / flushInvalidations | portado: cascada por contexto, desvinculación y liberación diferida |
| AG::Graph::remove_all_inputs | src/engine/cache/collection.cpp — atg::Graph::removeAllInputs | portado: desconexión con conservación de capacidad de entradas |
| AG::Subgraph::cache_fetch | src/engine/cache/access.h — atg::Graph::cached | portado: 280 bytes, 40 por tipo, hit y reutilización del más antiguo con edad ≥2 |
| AG::NodeCache::collect | src/engine/cache/node_cache.h — atg::NodeCache::collect | portado: envejecimiento solo de aparcados y expiración |
| AG::Graph::add_indirect_attribute | src/engine/offsets/access.h — atg::Graph::indirect | portado: reserva 40 y arista de salida inmediata en el origen |
| AG::Graph::create_offset_attribute | src/engine/offsets/access.h — atg::Graph::offset / slice | portado: reserva 16, rango declarado y atajo de offset cero |
| AG::Graph::add_input_dependencies | src/engine/offsets/views.cpp — atg::Graph::reserveOutput / outputTarget | portado: atraviesa offsets inmutables y reserva en directo o indirecto mutable |
| AG::Graph::resolve_offset | src/engine/offsets/views.cpp — atg::Graph::refreshView | portado: resolución mediante pila de evaluación y dependencias |
| AG::Graph::invalidate_all_values | src/engine/invalidation/values.cpp — atg::Graph::invalidateAllValues | portado: conserva valores y fuerza la siguiente evaluación de cada regla |
| AG::Graph::value_set | src/engine/subgraphs/graph.h — atg::Graph::set | portado: rechaza indirectos y escrituras a valores con lectores durante evaluación |
| AG::Subgraph::apply | src/engine/subgraphs/traversal.cpp — atg::Graph::forEach | portado: contexto, páginas locales, orden inverso de marcado y entrega diferida |
| AG::Subgraph::update | src/engine/subgraphs/traversal.cpp — atg::Graph::updateSubgraph | portado: gates de flags, candidatos inversos y recorrido iterativo |
| AG::Graph::compare_edge_values | src/engine/offsets/changes.cpp — atg::Graph::recordViewChanges | distinto: layouts y rangos declarados, comparadores C++; conserva cambios intermedios A→B→A |
| AG::Node::update_self | src/engine/subgraphs/graph.h — atg::Graph::stateful; src/engine/cache/access.h — atg::Graph::cached | distinto: callable y estado con propiedad C++, conserva valor, identidad y reservas al reciclar |
| AG::data::zone | src/engine/pages/pool.h — atg::PagePool::shared / take / give | portado: tabla compartida, reutiliza primero la página libre menor |
| AG::Subgraph::invalidate_and_delete_ | src/engine/invalidation/invalidate.cpp — atg::Graph::invalidate | portado: desvincula padres y difiere solo la raíz solicitada |
| AG::Graph::invalidate_subgraphs | src/engine/invalidation/invalidate.cpp — atg::Graph::flushInvalidations | portado: solicitudes LIFO; avisos completos antes de liberar |
| AG::Graph::remove_removed_output | src/engine/offsets/detach.cpp — atg::Graph::detachOffsetReaders; src/engine/cache/collection.cpp — atg::Graph::freeNode | portado: desconecta lectores sin ensuciarlos; atraviesa offsets y se detiene en indirectos mutables |
| AGGraphGetCounter / CounterQueryType | src/engine/subgraphs/graph.cpp — atg::Graph::counter | portado: los 14 selectores globales y por contexto |
| AGValueState / AGValueOptions / AGChangedValueFlags | src/engine/attributes/attribute.h — atg::ValueState / ValueOptions / ChangedValueFlags | portado: bits de estado, opciones de lectura y changedValue |
| WeakAttribute / OptionalAttribute | src/engine/attributes/attribute.h — atg::WeakAttribute / OptionalAttribute | portado: resolución segura de handles débiles y opcionales dentro y fuera de reglas |
| AG::Graph::Context / AGGraphCreateShared | src/engine/subgraphs/context.h — atg::GraphContext; src/engine/subgraphs/graph.cpp — atg::Graph::makeSharedContext | portado: contextos compartidos con contextID, callbacks de update e invalidación entre contextos |
| Subgraph.current / SubgraphLease | src/engine/subgraphs/scope.h — atg::SubgraphLease; src/engine/subgraphs/graph.h — atg::Graph::withCurrent | portado: scope thread-local y ciclo de vida RAII de subgrafos |
| External / Focus / Map | src/engine/rules/combinators.h — atg::Graph::external / focus / map | portado: atributos externos sin valor inicial y proyecciones/transformaciones con corte por igualdad |
| Storage::NodeTable | src/engine/storage/node_table.h — atg::NodeTable | portado: slab por bloques de 256 + arreglos SoA para propagación y detección de ciclos sin heap |
| AGTrace / Profiling | src/engine/tracing/trace.h — atg::TraceRecorder / ProfileSnapshot; src/engine/tracing/trace.cpp | portado: trazas con fast-path cero costo y perfilado de evaluaciones por atributo |
| AGTreeElement / AGTreeValue | src/engine/tree/tree.h, src/engine/tree/tree.cpp — atg::TreeElement / TreeValue | portado: pila de elementos por subgrafo, valores con clave y limpieza en invalidación |
| Graph+Description / SearchOptions | src/engine/debug/description.h, src/engine/debug/description.cpp — atg::Graph::findAttributes / description / dotDescription / jsonDescription / archiveJSON | portado: búsqueda filtrada, exportación en texto/DOT/JSON y archivo a disco |
| AGSubgraphIsAncestor / Parent / Child / Create2 | src/engine/subgraphs/graph.cpp — atg::Graph::isAncestor / parentCount / parent / childCount / child / makeSubgraphWithTreeOwner | portado: inspección iterativa de DAG, tags de hijos y treeOwner por subgrafo |
| AGAttributeValidate / AGGraphMutateAttribute | src/engine/subgraphs/graph.cpp — atg::Graph::validate / mutateBody | portado: validación de handles vivos y mutación de cuerpo con propagación y traza |
| AGGraphPrepareTrace / NamedEvent / .ag-trace / Global Profiling | src/engine/tracing/trace.h, src/engine/tracing/trace.cpp — atg::Graph::prepareTrace / registerNamedEvent / writeTraceFile / startGlobalProfiling / markProfile | portado: replay de snapshot, máscaras de eventos, registro por subsistema, archivo `.ag-trace`, perfilado global y marcas |
| AGDebugServerStart / Stop / CopyURL / Run | src/engine/debug/server.h, src/engine/debug/server.cpp — atg::DebugServer::start / stop / url / poll | portado: servidor TCP no-bloqueante multiplataforma (POSIX / WinSock) |
