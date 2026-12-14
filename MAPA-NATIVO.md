| Símbolo nativo | Nuestro archivo y función (atg::) | Estado |
|---|---|---|
| AG::AttributeID | src/identity/id.h — atg::Id | distinto: 64 bits (32 índice, 16 grafo, 16 generación) por requisito; el origen expone offsets de 32 bits |
| AG::data::zone::alloc_bytes | src/pages/zone.h — atg::Zone::allocate | portado: páginas 512, cabecera 24 y slow path lateral desde 257 bytes |
| AG::data::zone::alloc_slow | src/pages/zone.h — atg::Zone::allocate | portado: conserva la cola libre y agota la página actual al pasar a lateral |
| AG::data::zone::alloc_bytes_recycle | src/pages/zone.h — atg::Zone::recycle | portado: tamaño exacto, alineación y bloque más reciente |
| AG::data::zone::realloc_bytes | src/pages/zone.h — atg::Zone::reallocate | portado: crecimiento en sitio o traslado y devolución del bloque |
| AG::data::zone::_free_bytes | src/pages/zone.h — atg::Zone::give | portado: redondeo a 4 y remanente mínimo de 8 |
| AG::Subgraph::Subgraph | src/subgraphs/subgraph.cpp — atg::Graph::makeSubgraph | portado: propiedad de zona y contexto heredado |
| AG::Subgraph::add_child | src/subgraphs/subgraph.cpp — atg::Graph::addChild | portado: DAG, padres múltiples y tags de dos bits |
| AG::Subgraph::remove_child | src/subgraphs/subgraph.cpp — atg::Graph::removeChild | portado: swap-remove |
| AG::Graph::add_input | src/attributes/edges.cpp — atg::Graph::recordRead | portado: entradas ordenadas por reserva y salidas en el origen |
| AG::vector<InputEdge>::reserve_slow | src/attributes/edges.cpp — atg::Graph::recordRead | portado: capacidad inicial 2, doble, 5 bytes por entrada |
| AG::vector<OutputEdge>::reserve_slow | src/attributes/edges.cpp — atg::Graph::recordRead | portado: capacidad inicial 2, doble, 4 bytes por salida |
| AG::Graph::value_ref | src/subgraphs/graph.h — atg::Graph::value | portado: lectura perezosa con validación de identidad |
| AG::UpdateStack::update | src/evaluation/update.cpp — atg::Graph::update | distinto: pila explícita y coroutines C++20 para suspender lecturas, sin anidar la pila del sistema |
| AG::Graph::mark_changed | src/evaluation/update.cpp — atg::Graph::propagate | portado: propagación iterativa por salidas |
| AG::Graph::allocate_value | src/evaluation/update.cpp — atg::Graph::commitValue | portado: reserva perezosa, versión y corte por igualdad explícita |
| AG::Subgraph::invalidate_now | src/invalidation/invalidate.cpp — atg::Graph::invalidate / flushInvalidations | portado: cascada por contexto, desvinculación y liberación diferida |
| AG::Graph::remove_all_inputs | src/cache/collection.cpp — atg::Graph::removeAllInputs | portado: desconexión con conservación de capacidad de entradas |
| AG::Subgraph::cache_fetch | src/cache/access.h — atg::Graph::cached | portado: 280 bytes, 40 por tipo, hit y reutilización del más antiguo con edad ≥2 |
| AG::NodeCache::collect | src/cache/node_cache.h — atg::NodeCache::collect | portado: envejecimiento solo de aparcados y expiración |
| AG::Graph::add_indirect_attribute | src/offsets/access.h — atg::Graph::indirect | portado: reserva 40 y arista de salida inmediata en el origen |
| AG::Graph::create_offset_attribute | src/offsets/access.h — atg::Graph::offset / slice | portado: reserva 16, rango declarado y atajo de offset cero |
| AG::Graph::add_input_dependencies | src/offsets/views.cpp — atg::Graph::reserveOutput / outputTarget | portado: atraviesa offsets inmutables y reserva en directo o indirecto mutable |
| AG::Graph::resolve_offset | src/offsets/views.cpp — atg::Graph::refreshView | portado: resolución mediante pila de evaluación y dependencias |
| AG::Graph::invalidate_all_values | src/invalidation/values.cpp — atg::Graph::invalidateAllValues | portado: conserva valores y fuerza la siguiente evaluación de cada regla |
| AG::Graph::value_set | src/subgraphs/graph.h — atg::Graph::set | portado: rechaza indirectos y escrituras a valores con lectores durante evaluación |
| AG::Subgraph::apply | src/subgraphs/traversal.cpp — atg::Graph::forEach | portado: contexto, páginas locales, orden inverso de marcado y entrega diferida |
| AG::Subgraph::update | src/subgraphs/traversal.cpp — atg::Graph::updateSubgraph | portado: gates de flags, candidatos inversos y recorrido iterativo |
| AG::Graph::compare_edge_values | src/offsets/changes.cpp — atg::Graph::recordViewChanges | distinto: layouts y rangos declarados, comparadores C++; conserva cambios intermedios A→B→A |
| AG::Node::update_self | src/subgraphs/graph.h — atg::Graph::stateful; src/cache/access.h — atg::Graph::cached | distinto: callable y estado con propiedad C++, conserva valor, identidad y reservas al reciclar |
| AG::data::zone | src/pages/pool.h — atg::PagePool::shared / take / give | portado: tabla compartida, reutiliza primero la página libre menor |
| AG::Subgraph::invalidate_and_delete_ | src/invalidation/invalidate.cpp — atg::Graph::invalidate | portado: desvincula padres y difiere solo la raíz solicitada |
| AG::Graph::invalidate_subgraphs | src/invalidation/invalidate.cpp — atg::Graph::flushInvalidations | portado: solicitudes LIFO; avisos completos antes de liberar |
| AG::Graph::remove_removed_output | src/offsets/detach.cpp — atg::Graph::detachOffsetReaders; src/cache/collection.cpp — atg::Graph::freeNode | portado: desconecta lectores sin ensuciarlos; atraviesa offsets y se detiene en indirectos mutables |
| AGGraphGetCounter / CounterQueryType | src/subgraphs/graph.cpp — atg::Graph::counter | portado: los 14 selectores globales y por contexto |
| AGValueState / AGValueOptions / AGChangedValueFlags | src/attributes/attribute.h — atg::ValueState / ValueOptions / ChangedValueFlags | portado: bits de estado, opciones de lectura y changedValue |
| WeakAttribute / OptionalAttribute | src/attributes/attribute.h — atg::WeakAttribute / OptionalAttribute | portado: resolución segura de handles débiles y opcionales dentro y fuera de reglas |
| AG::Graph::Context / AGGraphCreateShared | src/subgraphs/context.h — atg::GraphContext; src/subgraphs/graph.cpp — atg::Graph::makeSharedContext | portado: contextos compartidos con contextID, callbacks de update e invalidación entre contextos |
| Subgraph.current / SubgraphLease | src/subgraphs/scope.h — atg::SubgraphLease; src/subgraphs/graph.h — atg::Graph::withCurrent | portado: scope thread-local y ciclo de vida RAII de subgrafos |
| External / Focus / Map | src/rules/combinators.h — atg::Graph::external / focus / map | portado: atributos externos sin valor inicial y proyecciones/transformaciones con corte por igualdad |
| Storage::NodeTable | src/storage/node_table.h — atg::NodeTable | portado: slab por bloques de 256 + arreglos SoA para propagación y detección de ciclos sin heap |
| AGTrace / Profiling | src/tracing/trace.h — atg::TraceRecorder / ProfileSnapshot; src/tracing/trace.cpp | portado: trazas con fast-path cero costo y perfilado de evaluaciones por atributo |
| AGTreeElement / AGTreeValue | src/tree/tree.h, src/tree/tree.cpp — atg::TreeElement / TreeValue | portado: pila de elementos por subgrafo, valores con clave y limpieza en invalidación |
| Graph+Description / SearchOptions | src/debug/description.h, src/debug/description.cpp — atg::Graph::findAttributes / description / dotDescription / jsonDescription / archiveJSON | portado: búsqueda filtrada, exportación en texto/DOT/JSON y archivo a disco |
| AGSubgraphIsAncestor / Parent / Child / Create2 | src/subgraphs/subgraph.cpp — atg::Graph::isAncestor / parentCount / parent / childCount / child / makeSubgraphWithTreeOwner | portado: inspección iterativa de DAG, tags de hijos y treeOwner por subgrafo |
| AGAttributeValidate / AGGraphMutateAttribute | src/subgraphs/graph.cpp — atg::Graph::validate / mutateBody | portado: validación de handles vivos y mutación de cuerpo con propagación y traza |
| AGGraphPrepareTrace / NamedEvent / .ag-trace / Global Profiling | src/tracing/trace.h, src/tracing/trace.cpp — atg::Graph::prepareTrace / registerNamedEvent / writeTraceFile / startGlobalProfiling / markProfile | portado: replay de snapshot, máscaras de eventos, registro por subsistema, archivo `.ag-trace`, perfilado global y marcas |
| AGDebugServerStart / Stop / CopyURL / Run | src/debug/server.h, src/debug/server.cpp — atg::DebugServer::start / stop / url / poll | portado: servidor TCP no-bloqueante multiplataforma (POSIX / WinSock) |
