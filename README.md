# AtomicGraph

Motor reactivo de atributos y dependencias del **Atomic SDK**, escrito en C++20 con ABI en C y adaptador para Swift.

## De qué se encarga
- **Grafo de dependencias:** evalúa reglas de forma perezosa y propaga invalidaciones solo a los nodos afectados.
- **Subgrafos e identidad:** gestiona el ciclo de vida, reutilización y validación de identificadores de atributos.
- **Portabilidad:** librería nativa en C++20 compatible con macOS y Windows, consumida desde Swift a través de su ABI C.

## Dependencias
- Ninguna dependencia de otros módulos Atomic.
