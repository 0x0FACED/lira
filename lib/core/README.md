# Lira Core

Локальные данные и доступ к книжным источникам:
1. `core/network/` — сетевые настройки книжных источников, включая SOCKS5.
2. `core/database/` — локальная база данных Drift (`AppDatabase`) для книг, прогресса чтения, закладок и выделений.
3. `features/.../domain/models/` — локальные DTO, например `BookDto`, `ReadingProgressDto` и `HighlightDto`.

## Использование БД
Инжектируйте `AppDatabase` через DI в репозитории для доступа к DAO.
