#include "subgraphs/graph.h"
#include <algorithm>
namespace atg {
void Graph::recordRead(Id consumer, Id source, bool read, bool always, bool reserveOutput) {
    auto& n = node(consumer); auto& s = node(source);
    if (n.kind != NodeKind::direct && !always) throw std::logic_error("Non-direct reader");
    if (consumer == source) throw std::logic_error("Cyclic edge");
    auto found = std::find_if(n.inputs.begin(), n.inputs.end(),
                              [&](auto& e) { return e.source == source; });
    if (found != n.inputs.end()) {
        found->read |= read; found->always |= always; return;
    }
    if (n.kind == NodeKind::direct && n.inputs.size() == n.inputCapacity) {
        n.inputCapacity = n.inputCapacity ? n.inputCapacity * 2 : 2;
        subgraph(n.owner).zone.reallocate(n.inputBlock, n.inputCapacity * 5, 1);
    }
    if (reserveOutput) this->reserveOutput(source);
    InputEdge edge{source, s.version, read, true, always, reserveOutput ? outputTarget(source) : Id{}};
    auto position = std::lower_bound(n.inputs.begin(), n.inputs.end(), s.reservation.offset(),
        [&](auto& e, auto offset) { return node(e.source).reservation.offset() < offset; });
    n.inputs.insert(position, edge); s.outputs.push_back(consumer);
    if (!traces_.empty()) emitTrace(TraceEventKind::addEdge, consumer, source);
}
std::vector<Id> Graph::inputs(Id id) const {
    std::vector<Id> result;
    for (auto& e : node(id).inputs) result.push_back(e.source);
    return result;
}
}
