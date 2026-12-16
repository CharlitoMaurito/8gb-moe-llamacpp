# Magyar összefoglaló

Ez a repó azt mutatja meg, hogyan fut egy 35B-s MoE modell (Qwen4 35B-A3B) 8 GB-os laptop-GPU-n 64k kontextussal kb. 35 token/s sebességgel, minőségromlás nélkül, és hogyan használhatja ugyanazt a modellt több helyi program egyszerre.

- **A mérés:** üres gépen, ugyanazzal a GGUF-fájllal az Ollama kb. 19 t/s-t adott, a llama.cpp `--fit on` kb. 35 t/s-t (kb. 1,85-szörös). A gép RTX 4060 Laptop 8 GB, i9-12900H és 32 GB DDR5.
- **Router:** egy llama-server több modellel. Egyszerre egy modell van betöltve, és tétlenség után kiürül.
- **`link-ollama-model.ps1`:** az Ollamával már letöltött modellt hardlinkkel köti be a llama.cpp-nek, így nem foglal plusz helyet. A több részre osztott modelleket is kezeli.
- **`llm_kompat.py`:** az Ollama `/api/chat`-re írt kód egy sor cserével átáll a llama-serverre. A képek, a JSON-séma és a gondolkodási szintek is működnek.
- **`pause-watcher.ps1`:** szünetelteti a háttér-ügynököt, amíg más modellt használsz, utána magától visszaindítja.

A részletek a [README.md](README.md)-ben vannak, angolul.
