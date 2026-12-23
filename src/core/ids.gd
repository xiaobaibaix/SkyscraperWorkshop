extends RefCounted
## 实体 ID 编解码（32 位以内整数）：
## 高 4 位 = kind，接下来 8 位 = generation，低 20 位 = index（约 100 万）。

const KIND_BITS := 4
const GEN_BITS := 8
const INDEX_BITS := 20
const INDEX_MASK := (1 << INDEX_BITS) - 1
const GEN_MASK := (1 << GEN_BITS) - 1
const KIND_MASK := (1 << KIND_BITS) - 1

static func make(kind: int, index: int, gen: int = 0) -> int:
	return ((kind & KIND_MASK) << (GEN_BITS + INDEX_BITS)) | ((gen & GEN_MASK) << INDEX_BITS) | (index & INDEX_MASK)

static func kind_of(id: int) -> int:
	return (id >> (GEN_BITS + INDEX_BITS)) & KIND_MASK

static func gen_of(id: int) -> int:
	return (id >> INDEX_BITS) & GEN_MASK

static func index_of(id: int) -> int:
	return id & INDEX_MASK
