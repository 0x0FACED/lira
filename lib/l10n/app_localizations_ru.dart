// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Russian (`ru`).
class AppLocalizationsRu extends AppLocalizations {
  AppLocalizationsRu([String locale = 'ru']) : super(locale);

  @override
  String get appTitle => 'Lira';

  @override
  String get signIn => 'Войти';

  @override
  String get yourLibrary => 'Ваша персональная библиотека';

  @override
  String get library => 'Библиотека';

  @override
  String get interfaceFontSize => 'Размер шрифта интерфейса';

  @override
  String get interfaceFontSizeHint => 'Не меняет размер текста книги в ридере.';

  @override
  String get libraryBooksPerRow => 'Книг в ряд';

  @override
  String get libraryTwoBooksPerRow => '2 книги в ряд';

  @override
  String get libraryThreeBooksPerRow => '3 книги в ряд';

  @override
  String get libraryLayout => 'Вид библиотеки';

  @override
  String get libraryGridView => 'Обложки';

  @override
  String get libraryListView => 'Список';

  @override
  String get librarySortBy => 'Сортировка';

  @override
  String get librarySortAndFilters => 'Сортировка и фильтры';

  @override
  String get libraryClearLabelFilter => 'Сбросить фильтр по метке';

  @override
  String get libraryFormat => 'Формат';

  @override
  String get libraryClearFormatFilter => 'Сбросить фильтр по формату';

  @override
  String get librarySortAdded => 'Дата добавления';

  @override
  String get librarySortRecent => 'Последнее открытие';

  @override
  String get librarySortProgress => 'Прогресс';

  @override
  String get librarySortTitle => 'Название';

  @override
  String get librarySortAuthor => 'Автор';

  @override
  String get libraryAllBooks => 'Все книги';

  @override
  String get libraryFavorites => 'Избранное';

  @override
  String get libraryNoFavorites => 'В избранном пока нет книг';

  @override
  String get libraryUnread => 'Не начаты';

  @override
  String get libraryInProgress => 'Читаю';

  @override
  String get libraryFinished => 'Прочитаны';

  @override
  String get libraryLabels => 'Жанры и теги';

  @override
  String get libraryClearFilters => 'Сбросить фильтры';

  @override
  String get libraryNoMatchingBooks => 'В этой подборке нет книг';

  @override
  String libraryBookCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count книги',
      many: '$count книг',
      few: '$count книги',
      one: '$count книга',
    );
    return '$_temp0';
  }

  @override
  String get bookGenres => 'Жанры';

  @override
  String get bookTags => 'Теги';

  @override
  String get bookAddGenre => 'Добавить жанр';

  @override
  String get bookAddTag => 'Добавить тег';

  @override
  String get bookAddLabels => 'Добавить метки';

  @override
  String bookPageCountCompact(String count) {
    return '$count с.';
  }

  @override
  String get bookLabelsEmpty =>
      'Добавьте жанры и теги, чтобы быстрее находить книгу в библиотеке.';

  @override
  String get bookEditError => 'Не удалось сохранить информацию о книге.';

  @override
  String get bookShare => 'Поделиться';

  @override
  String get exportBook => 'Сохранить копию';

  @override
  String get bookExportMenu => 'Экспорт книги';

  @override
  String get bookCopyFile => 'Копировать файл';

  @override
  String get bookFileCopied => 'Файл книги скопирован в буфер обмена';

  @override
  String get bookCopyFileError =>
      'Не удалось скопировать файл книги в буфер обмена.';

  @override
  String bookExportSaved(String path) {
    return 'Книга сохранена: $path';
  }

  @override
  String get bookExportError => 'Не удалось экспортировать книгу.';

  @override
  String get bookExportFileMissing =>
      'Файл книги больше недоступен на этом устройстве.';

  @override
  String get bookExportUnsupportedFormat =>
      'Можно экспортировать только книги в EPUB, PDF, FB2 и FB2.ZIP.';

  @override
  String get bookExportSameFile =>
      'Выберите другое место, чтобы не перезаписать исходный файл.';

  @override
  String get bookMarkRead => 'Отметить прочитанной';

  @override
  String get bookUnmarkRead => 'Снять отметку «Прочитано»';

  @override
  String get bookReadStatus => 'Прочитано';

  @override
  String get bookReadMarkError => 'Не удалось изменить отметку о прочтении.';

  @override
  String get bookAddFavorite => 'Добавить в избранное';

  @override
  String get bookRemoveFavorite => 'Удалить из избранного';

  @override
  String get bookFavoriteStatus => 'В избранном';

  @override
  String get bookFavoriteError => 'Не удалось обновить избранное.';

  @override
  String get bookDeleteError => 'Не удалось удалить книгу из библиотеки.';

  @override
  String bookDeleteWarning(String title) {
    return 'Удалить «$title» из библиотеки на этом устройстве? Прогресс чтения, закладки, выделения, жанры и теги книги тоже будут удалены. Исходный файл книги не будет удалён. Это действие нельзя отменить.';
  }

  @override
  String get openLibraryFind => 'Найти в Open Library';

  @override
  String get openLibrarySettingsGroup => 'Метаданные библиотеки';

  @override
  String get openLibraryAutoTitle => 'Дополнять сведения из Open Library';

  @override
  String get openLibraryAutoHint =>
      'По умолчанию выключено. Для поиска недостающих сведений автоматически отправляется только ISBN. Файл книги никогда не загружается.';

  @override
  String get openLibrarySearchHint =>
      'ISBN поможет найти конкретное издание. Если его нет, ищите по названию и автору. Изменения сохранятся только после проверки и подтверждения.';

  @override
  String get openLibrarySearchByIsbn => 'ISBN';

  @override
  String get openLibrarySearchByText => 'Название и автор';

  @override
  String get openLibraryIsbnInvalid => 'Введите корректный ISBN-10 или ISBN-13';

  @override
  String get openLibrarySearchRequired => 'Введите название или автора';

  @override
  String get openLibrarySearching => 'Поиск в Open Library…';

  @override
  String get openLibraryNoResults =>
      'Совпадений нет. Попробуйте поиск по названию и автору или другой ISBN.';

  @override
  String get openLibraryTextNoResults => 'Совпадений нет';

  @override
  String get openLibrarySearchShorter => 'Искать по короткому запросу';

  @override
  String get openLibraryNetworkError =>
      'Не удалось связаться с Open Library. Проверьте соединение и повторите поиск.';

  @override
  String get openLibraryHintsError =>
      'Не удалось прочитать ISBN книги. Можно искать по названию и автору.';

  @override
  String get openLibraryWork => 'Произведение';

  @override
  String get openLibraryEdition => 'Издание';

  @override
  String get openLibraryPreview => 'Проверка сведений о книге';

  @override
  String get openLibraryPreviewHint =>
      'Выберите сведения для применения. Существующие жанры и теги сохранятся, невыбранные поля не изменятся.';

  @override
  String get openLibraryCurrent => 'Сейчас';

  @override
  String get openLibraryNew => 'Из Open Library';

  @override
  String get openLibraryNoData => 'Нет данных';

  @override
  String get openLibraryUnchanged => 'Уже совпадает';

  @override
  String get openLibraryCover => 'Обложка';

  @override
  String get openLibraryCoverLoading => 'Загрузка обложки…';

  @override
  String get openLibraryCoverMissing =>
      'Обложка недоступна. Остальные сведения можно применить.';

  @override
  String get openLibraryCoverError =>
      'Не удалось загрузить обложку. Остальные сведения можно применить.';

  @override
  String get openLibraryCoverRetry => 'Повторить загрузку обложки';

  @override
  String get openLibrarySource => 'Открыть источник в Open Library';

  @override
  String get openLibrarySourceError => 'Не удалось открыть ссылку на источник';

  @override
  String get openLibraryBack => 'К результатам';

  @override
  String get openLibraryApply => 'Применить выбранное';

  @override
  String get openLibrarySaving => 'Сохранение…';

  @override
  String get openLibrarySaveError =>
      'Не удалось применить сведения. Возможно, книга изменена или удалена. Закройте окно и откройте его заново перед повторной попыткой.';

  @override
  String get bookContinueReading => 'Продолжить чтение';

  @override
  String get bookFileInfo => 'Информация о файле';

  @override
  String get search => 'Поиск';

  @override
  String get settings => 'Настройки';

  @override
  String get settingsReadingAppearance => 'Чтение и внешний вид';

  @override
  String get settingsLocalLibrarySync => 'Локальная библиотека и синхронизация';

  @override
  String get settingsNetwork => 'Сеть';

  @override
  String get noBooks => 'В библиотеке нет книг';

  @override
  String get noBooksHint => 'Нажмите + чтобы добавить первую книгу';

  @override
  String get importBook => 'Импорт книги';

  @override
  String get deleteBook => 'Удалить книгу';

  @override
  String get cancel => 'Отмена';

  @override
  String get delete => 'Удалить';

  @override
  String get readBook => 'Читать';

  @override
  String get openBook => 'Открыть';

  @override
  String get duplicateBookError => 'Эта книга уже есть в вашей библиотеке.';

  @override
  String get searchBooks => 'Поиск книг';

  @override
  String get searchBooksHint =>
      'Поиск книг онлайн будет доступен в следующем обновлении.\nВы сможете искать в z-library и скачивать книги прямо в приложение.';

  @override
  String get theme => 'Тема';

  @override
  String get themeDark => 'Тёмная';

  @override
  String get language => 'Язык';

  @override
  String get languageEn => 'Русский';

  @override
  String get themeComingSoon => 'Переключение темы скоро будет доступно';

  @override
  String get languageComingSoon => 'Выбор языка скоро будет доступен';

  @override
  String get about => 'О приложении';

  @override
  String get version => 'Версия';

  @override
  String get sourceCode => 'Исходный код на GitHub';

  @override
  String get sourceCodeError =>
      'Не удалось открыть исходный код на GitHub в браузере.';

  @override
  String get editBook => 'Редактировать';

  @override
  String get editBookTitle => 'Название';

  @override
  String get editBookAuthor => 'Автор';

  @override
  String get save => 'Сохранить';

  @override
  String get details => 'Информация';

  @override
  String get size => 'Размер';

  @override
  String get pages => 'Страниц';

  @override
  String get added => 'Добавлена';

  @override
  String get unknown => 'Неизвестно';

  @override
  String get tableOfContents => 'Оглавление';

  @override
  String get tocComingSoon =>
      'Оглавление будет доступно в следующем обновлении.';

  @override
  String get readerSettings => 'Настройки чтения';

  @override
  String get readerPreviewTitle => 'Предпросмотр чтения';

  @override
  String get readerPreviewBook => 'Пример книги';

  @override
  String get readerCurrentBook => 'Текущая книга';

  @override
  String get readerPreviewError => 'Не удалось открыть пример книги.';

  @override
  String get readerCloseSettings => 'Закрыть настройки чтения';

  @override
  String get readerCustomize => 'Настроить ридер';

  @override
  String get readerVertical => 'Вертикально';

  @override
  String get readerHorizontal => 'Горизонтально';

  @override
  String get readerFont => 'Шрифт';

  @override
  String get readerTwoPageSpread => 'Разворот на 2 страницы';

  @override
  String get readerShowPageNumber => 'Показывать номер страницы';

  @override
  String get readerPageNumberAlignment => 'Положение номера страницы';

  @override
  String get readerPageNumberAlignLeft => 'Номер страницы слева';

  @override
  String get readerPageNumberAlignCenter => 'Номер страницы по центру';

  @override
  String get readerPageNumberAlignRight => 'Номер страницы справа';

  @override
  String readerPageNumberOf(int page, int total) {
    return 'Страница $page из $total';
  }

  @override
  String readerEstimatedPageNumberOf(int page, int total) {
    return 'Приблизительная страница $page из $total';
  }

  @override
  String get highlightSaved => 'Выделение сохранено';

  @override
  String get errorLoadingBook => 'Ошибка загрузки книги';

  @override
  String get errorLoadingProgress => 'Ошибка загрузки прогресса';

  @override
  String get failedToInitReader => 'Не удалось инициализировать движок чтения.';

  @override
  String get noChapters => 'В этом EPUB нет доступных глав.';

  @override
  String get searchLibrary => 'Поиск';

  @override
  String get libraryReadingProgress => 'Прогресс чтения';

  @override
  String get downloadCancelled => 'Загрузка отменена';

  @override
  String get zLibrary => 'Z-Library';

  @override
  String get zLibraryLogin => 'Вход в Z-Library';

  @override
  String get zLibraryEmail => 'Email';

  @override
  String get zLibraryPassword => 'Пароль';

  @override
  String zLibraryLoggedIn(String email) {
    return 'Вошли как $email';
  }

  @override
  String get zLibraryNotLoggedIn => 'Вы не вошли';

  @override
  String get zLibraryLogout => 'Выйти';

  @override
  String get themeLight => 'Светлая';

  @override
  String get proxyHost => 'Хост';

  @override
  String get proxyPort => 'Порт';

  @override
  String get searchBothSources => 'Оба источника';

  @override
  String get searchAllFormats => 'Все форматы';

  @override
  String get searchSort => 'Сортировка';

  @override
  String get searchSortRelevance => 'По релевантности';

  @override
  String get searchSortTitleAsc => 'Название: А—Я';

  @override
  String get searchSortTitleDesc => 'Название: Я—А';

  @override
  String get searchSortAuthorAsc => 'Автор: А—Я';

  @override
  String get searchLoading => 'Ищем на книжных полках…';

  @override
  String get searchNoResults => 'Книги не найдены';

  @override
  String get searchNoFilterResults => 'Нет книг с такими фильтрами';

  @override
  String get searchResetFilters => 'Сбросить фильтры';

  @override
  String get searchFailed => 'Поиск недоступен';

  @override
  String get searchRetry => 'Попробовать снова';

  @override
  String get searchSourcesPartialFailure =>
      'Часть источников недоступна. Показываем то, что удалось найти.';

  @override
  String get cancelDownload => 'Отменить загрузку';

  @override
  String get downloadBook => 'Скачать книгу';

  @override
  String get searchAnnaDescription =>
      'Ищите книги по названию, автору или ISBN в Anna’s Archive.';

  @override
  String get searchZLibraryDescription =>
      'Найдите следующую книгу в Z-Library. Для загрузки войдите в аккаунт в настройках.';

  @override
  String get searchBothDescription =>
      'Поиск одновременно в Anna’s Archive и Z-Library.';

  @override
  String searchResultsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count книги',
      many: '$count книг',
      few: '$count книги',
      one: '$count книга',
    );
    return '$_temp0';
  }

  @override
  String get highlights => 'Выделения';

  @override
  String get highlightsEmpty => 'Выделений пока нет';

  @override
  String get highlightsEmptyHint =>
      'Выделите текст в книге, чтобы сохранить выделение или заметку.';

  @override
  String get highlightsLoadError => 'Не удалось загрузить выделения';

  @override
  String get annotations => 'Заметки и закладки';

  @override
  String get bookmarks => 'Закладки';

  @override
  String get bookmarksEmpty => 'Закладок пока нет';

  @override
  String get bookmarksEmptyHint =>
      'Нажмите кнопку закладки в читалке, чтобы сохранить место чтения.';

  @override
  String get bookmarksLoadError => 'Не удалось загрузить закладки';

  @override
  String bookmarkPosition(String percentage) {
    return 'Позиция: $percentage';
  }

  @override
  String get addBookmark => 'Добавить закладку';

  @override
  String get removeBookmark => 'Удалить закладку';

  @override
  String bookmarkSaveError(String error) {
    return 'Не удалось сохранить закладку: $error';
  }

  @override
  String bookmarkDeleteError(String error) {
    return 'Не удалось удалить закладку: $error';
  }

  @override
  String highlightDeleteError(String error) {
    return 'Не удалось удалить выделение: $error';
  }

  @override
  String noteSaveError(String error) {
    return 'Не удалось сохранить заметку: $error';
  }

  @override
  String get addNote => 'Добавить заметку';

  @override
  String get editNote => 'Изменить заметку';

  @override
  String get noteHint => 'Ваша заметка…';

  @override
  String get copyText => 'Копировать';

  @override
  String get copied => 'Скопировано';

  @override
  String get highlightText => 'Выделить';

  @override
  String get readerHighlightActions => 'Действия с выделением';

  @override
  String readerHighlightColor(String color) {
    return 'Цвет выделения: $color';
  }

  @override
  String get readerHighlightDefault => 'По умолчанию';

  @override
  String get readerHighlightYellow => 'Жёлтый';

  @override
  String get readerHighlightGreen => 'Зелёный';

  @override
  String get readerHighlightBlue => 'Голубой';

  @override
  String get readerHighlightPink => 'Розовый';

  @override
  String get readerDeleteHighlight => 'Удалить выделение';

  @override
  String get readerDeleteHighlightConfirm => 'Удалить это выделение?';

  @override
  String get tableOfContentsUnavailable => 'Оглавление недоступно';

  @override
  String get readerSansSerif => 'Без засечек';

  @override
  String get readerSerif => 'С засечками';

  @override
  String get readerMonospace => 'Моноширинный';

  @override
  String get readerFontSize => 'Размер шрифта';

  @override
  String get readerLineHeight => 'Межстрочный интервал';

  @override
  String get readerPageMargins => 'Отступы страницы';

  @override
  String get readerPageHeight => 'Высота страницы';

  @override
  String get readerBackground => 'Фон страницы';

  @override
  String get readerTypography => 'Шрифт';

  @override
  String get readerLayout => 'Макет';

  @override
  String get readerColors => 'Цвета';

  @override
  String get readerFontWeight => 'Насыщенность шрифта';

  @override
  String get readerParagraphIndent => 'Красная строка';

  @override
  String get readerParagraphSpacing => 'Интервал между абзацами';

  @override
  String get readerEmUnit => 'em';

  @override
  String get readerHyphenation => 'Перенос слов';

  @override
  String get readerHyphenationHint =>
      'Переносить слова по правилам языка книги.';

  @override
  String get readerReadingMode => 'Режим чтения';

  @override
  String get readerTextAlignment => 'Выравнивание текста';

  @override
  String get readerAlignOriginal => 'Как в книге';

  @override
  String get readerAlignLeft => 'По левому краю';

  @override
  String get readerAlignJustify => 'По ширине';

  @override
  String get readerPalette => 'Палитра чтения';

  @override
  String get readerPaletteDay => 'Дневная';

  @override
  String get readerPalettePaper => 'Бумага';

  @override
  String get readerPaletteDark => 'Чёткая тёмная';

  @override
  String get readerPaletteEvening => 'Тёплый вечер';

  @override
  String get readerPaletteHint =>
      'Палитра задаёт цвета страницы, текста, ссылок и выделения, не меняя дополнительное затемнение.';

  @override
  String get readerTextColor => 'Цвет текста';

  @override
  String get readerHexColor => 'Цвет в HEX';

  @override
  String get readerEditColor => 'Изменить цвет';

  @override
  String get readerHexColorError =>
      'Введите шесть шестнадцатеричных цифр, например #AABBCC.';

  @override
  String get readerTextContrast => 'Контраст текста';

  @override
  String get readerTextContrastHint =>
      'При 100% используется выбранный цвет текста. Меньшие значения приближают его к цвету фона.';

  @override
  String get readerAdditionalDimming => 'Дополнительное затемнение';

  @override
  String get readerAdditionalDimmingHint =>
      'Затемняет всю страницу, включая буквы. Не меняет системную яркость устройства.';

  @override
  String readerSavePositionError(String error) {
    return 'Не удалось сохранить позицию чтения: $error';
  }

  @override
  String highlightSaveError(String error) {
    return 'Не удалось сохранить выделение: $error';
  }

  @override
  String bookDownloaded(String title) {
    return '«$title» добавлена в библиотеку';
  }

  @override
  String get updateSource => 'Официальные релизы на GitHub';

  @override
  String get updateCheckAction => 'Проверить обновления';

  @override
  String get updateCheckHint => 'Проверьте, доступна ли новая версия Lira.';

  @override
  String get updateChecking => 'Проверяем обновления…';

  @override
  String get updateUpToDate => 'У вас последняя версия.';

  @override
  String updateAvailable(String version) {
    return 'Доступна версия $version';
  }

  @override
  String updateDownloading(String percent, String received, String total) {
    return 'Скачивание: $percent · $received / $total МБ';
  }

  @override
  String updateReady(String version) {
    return 'Версия $version готова к установке';
  }

  @override
  String get updateOpeningInstaller => 'Открываем системный установщик…';

  @override
  String updateDownloadAction(String size) {
    return 'Скачать APK · $size МБ';
  }

  @override
  String get updateInstallAction => 'Установить обновление';

  @override
  String get updateInstallHint =>
      'Android попросит подтвердить установку. Библиотека и настройки сохранятся.';

  @override
  String get updateReleaseAction => 'Открыть релиз на GitHub';

  @override
  String get updateExternalHint =>
      'Скачайте и установите версию для своего устройства со страницы релиза.';

  @override
  String get updateNoApk =>
      'В этом релизе нет APK с проверяемой контрольной суммой. Варианты установки — на странице релиза.';

  @override
  String get updateUnavailable => 'Опубликованных релизов пока нет.';

  @override
  String get updateNetworkError =>
      'Не удалось проверить обновления. Проверьте подключение и попробуйте ещё раз.';

  @override
  String get updateRateLimited =>
      'Достигнут лимит запросов GitHub. Попробуйте позже.';

  @override
  String get updateInvalidRelease => 'Не удалось проверить данные релиза.';

  @override
  String get updateDownloadError =>
      'Не удалось скачать обновление. Попробуйте скачать его ещё раз.';

  @override
  String get updateChecksumError =>
      'Скачанный APK не прошёл проверку. Скачайте его ещё раз.';

  @override
  String get updatePermissionHint =>
      'Разрешите Lira установку из неизвестных источников в настройках Android, затем снова нажмите «Установить обновление».';

  @override
  String get updateSignatureError =>
      'APK подписан другим ключом и не может обновить установленное приложение.';

  @override
  String get updateInvalidApk =>
      'Этот APK не подходит для обновления установленной версии Lira.';

  @override
  String get updateInstallError =>
      'Не удалось открыть установщик Android. Попробуйте ещё раз или откройте страницу релиза.';

  @override
  String get updateReleaseError =>
      'Не удалось открыть страницу релиза в браузере.';

  @override
  String get discover => 'Подборка';

  @override
  String get discoverSources => 'Источники';

  @override
  String get discoverViewAll => 'Все';

  @override
  String discoverViewAllFrom(String source) {
    return 'Все материалы источника «$source»';
  }

  @override
  String get discoverSearchHint => 'Поиск книг, статей и RFC';

  @override
  String get discoverSourceSearchHint => 'Поиск в этом источнике';

  @override
  String get discoverSourcesSearchHint => 'Название или описание источника';

  @override
  String get discoverBooks => 'Книги';

  @override
  String get discoverArticles => 'Статьи';

  @override
  String get discoverDocuments => 'RFC';

  @override
  String get discoverSelectedOnly => 'Только выбранные';

  @override
  String get discoverTopic => 'Тема';

  @override
  String get discoverAllTopics => 'Все темы';

  @override
  String get discoverTopicTechnology => 'Технологии';

  @override
  String get discoverTopicEconomics => 'Экономика';

  @override
  String get discoverTopicNature => 'Природа';

  @override
  String get discoverTopicHistory => 'История';

  @override
  String get discoverTopicCulture => 'Культура';

  @override
  String get discoverTopicPsychology => 'Психология';

  @override
  String get discoverTopicScience => 'Наука';

  @override
  String get discoverContentLanguage => 'Язык публикаций';

  @override
  String get discoverAllLanguages => 'Все языки';

  @override
  String get discoverLanguageRussian => 'Русский';

  @override
  String get discoverLanguageEnglish => 'Английский';

  @override
  String get discoverLanguageMultilingual => 'Несколько языков';

  @override
  String discoverSourceTopics(String topics) {
    return 'Темы: $topics';
  }

  @override
  String discoverSourceContentLanguage(String language) {
    return 'Язык публикаций: $language';
  }

  @override
  String discoverSelectedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Выбрано $count источника',
      many: 'Выбрано $count источников',
      few: 'Выбрано $count источника',
      one: 'Выбран $count источник',
    );
    return '$_temp0';
  }

  @override
  String discoverSourcePosition(int position) {
    return 'Позиция $position';
  }

  @override
  String get discoverMoveUp => 'Переместить источник выше';

  @override
  String get discoverMoveDown => 'Переместить источник ниже';

  @override
  String get discoverSavingSources => 'Сохраняем выбор…';

  @override
  String get discoverSourcesSaved => 'Выбор сохранён на устройстве';

  @override
  String get discoverSourcesSaveError =>
      'Не удалось сохранить выбор источников';

  @override
  String get discoverNoSources => 'Выберите источники';

  @override
  String get discoverNoSourcesHint =>
      'Включите источники, чтобы видеть их публикации и искать в них.';

  @override
  String get discoverNoMatchingSources => 'Источники не найдены';

  @override
  String get discoverSearchOnly => 'Всё готово к поиску';

  @override
  String get discoverSearchOnlyHint =>
      'Выбранные книжные каталоги доступны через поиск. Найдите книгу в EPUB или PDF в строке выше.';

  @override
  String get discoverSearchSourceHint =>
      'Ищите в этом каталоге по названию, автору или ISBN.';

  @override
  String get discoverSearchPrompt => 'Что хотите почитать?';

  @override
  String get discoverSearchPromptHint =>
      'Поиск идёт только по выбранным источникам. Переключайте категории, чтобы увидеть отдельные результаты.';

  @override
  String get discoverNoMaterials => 'Публикации не найдены';

  @override
  String get discoverFeedError => 'Не удалось загрузить публикации';

  @override
  String get discoverSearchError => 'Не удалось выполнить поиск в источнике';

  @override
  String get discoverRecentOnly => 'Поиск только среди недавних публикаций';

  @override
  String get discoverWholeCatalog => 'Поиск по всему каталогу RFC';

  @override
  String get discoverCachedFeed =>
      'Показаны сохранённые публикации. Обновите, чтобы повторить загрузку.';

  @override
  String discoverUpdated(String date) {
    return 'Обновлено $date';
  }

  @override
  String get discoverRefresh => 'Обновить публикации';

  @override
  String get discoverRead => 'Читать в Lira';

  @override
  String get discoverSave => 'Сохранить в библиотеку';

  @override
  String get discoverSaved => 'Сохранено в библиотеке';

  @override
  String discoverSavedMessage(String title) {
    return '«$title» сохранено в библиотеку';
  }

  @override
  String get discoverPreparing => 'Готовим к чтению…';

  @override
  String get discoverPrepareError =>
      'Не удалось подготовить публикацию. Попробуйте ещё раз.';

  @override
  String get discoverSaveError =>
      'Не удалось сохранить публикацию. Попробуйте ещё раз.';

  @override
  String get discoverOpenOriginal => 'Открыть оригинал';

  @override
  String get discoverOpenOriginalError =>
      'Не удалось открыть оригинал в браузере.';

  @override
  String get discoverMaterialDetails => 'Публикация';

  @override
  String get discoverClearAll => 'Снять выбор';

  @override
  String get zLibraryMirrors => 'Зеркала Z-Library';

  @override
  String get zLibraryMirrorsSettingsHint => 'Для поиска, входа и скачивания';

  @override
  String get zLibraryMirrorsHint =>
      'Зеркала — запасные адреса одного каталога. Если адрес недоступен, Lira пробует следующий по списку, а не отправляет одинаковый поиск во все зеркала.';

  @override
  String get zLibraryMirrorsTrustWarning =>
      'Добавляйте только доверенные адреса. Настроенные зеркала могут получать вашу сессию Z-Library или данные для входа. Найденные адреса не включаются без просмотра и сохранения.';

  @override
  String get zLibraryMirrorsField => 'Адреса зеркал';

  @override
  String get zLibraryMirrorsFieldHint =>
      'По одному HTTPS-адресу в строке, в порядке приоритета. Можно вставить домен без https://.';

  @override
  String get zLibraryMirrorInvalid =>
      'Нужен хотя бы один HTTPS-адрес без пути, параметров запроса и встроенных данных для входа.';

  @override
  String get zLibraryMirrorsSaving => 'Сохраняем…';

  @override
  String get zLibraryMirrorsSaved => 'Список зеркал сохранён';

  @override
  String get zLibraryMirrorsSaveError =>
      'Не удалось сохранить зеркала. Продолжает действовать прежний список.';

  @override
  String get zLibraryMirrorsFind => 'Найти зеркала';

  @override
  String get zLibraryMirrorsFinding => 'Ищем зеркала…';

  @override
  String get zLibraryMirrorsRestore => 'Вернуть известные адреса';

  @override
  String get zLibraryMirrorsFound => 'Проверка найденных зеркал';

  @override
  String get zLibraryMirrorsReviewHint =>
      'Адреса получены из справки о доступе Z-Library. Проверьте их перед добавлением: доступность зависит от сети.';

  @override
  String get zLibraryMirrorsAddSelected => 'Добавить выбранные';

  @override
  String get zLibraryMirrorsReviewSave =>
      'Адреса добавлены в редактор. Нажмите «Сохранить», чтобы использовать новый список.';

  @override
  String get zLibraryMirrorDirectoryHint =>
      'Список берётся из публичного файла Z-Library о доступе, а не из непроверенного стороннего каталога зеркал.';

  @override
  String get zLibraryMirrorDirectoryOpen =>
      'Открыть официальную справку о доступе';

  @override
  String get zLibraryMirrorDirectoryError =>
      'Не удалось получить официальный список. Источник может быть недоступен или требовать проверку в браузере. Откройте справку о доступе или отредактируйте известные адреса вручную.';

  @override
  String get zLibraryMirrorDirectoryOpenError =>
      'Не удалось открыть справку о доступе.';

  @override
  String get annaSessionTitle => 'Доступ Anna’s Archive';

  @override
  String get annaSessionHint =>
      'Anna’s Archive может требовать проверку браузера перед поиском. После обычного прохождения проверки можно использовать сессию браузера здесь. Она отправляется только на выбранный официальный домен.';

  @override
  String get annaSessionDomain => 'Домен проверенного браузера';

  @override
  String get annaSessionOpen => 'Открыть поиск в браузере';

  @override
  String get annaSessionConnectionWarning =>
      'Браузер и Lira должны использовать одно соединение или выходной IP прокси и одинаковый User-Agent. Сессия без прокси не снимает блокировку прокси. Истёкшую проверку нужно пройти заново.';

  @override
  String get annaSessionInstructions =>
      'После проверки откройте инструменты разработчика браузера → Network → успешный запрос /search → Request Headers. Скопируйте сюда значения Cookie и User-Agent. Не передавайте их другим людям. Они сохраняются только на этом устройстве.';

  @override
  String get annaSessionToggleCookies => 'Показать или скрыть Cookie браузера';

  @override
  String get annaSessionClear => 'Удалить сессию';

  @override
  String get annaSessionSaved => 'Сессия браузера сохранена';

  @override
  String get annaSessionCleared => 'Сессия браузера удалена';

  @override
  String get annaSessionInvalid =>
      'Выберите официальный домен, укажите корректный заголовок Cookie и соответствующий User-Agent.';

  @override
  String get annaSessionSaveError => 'Не удалось сохранить сессию браузера.';

  @override
  String get readerSearch => 'Поиск по книге';

  @override
  String get readerSearchHint => 'Слово или фраза';

  @override
  String get readerSearchPrompt =>
      'Найдите нужный фрагмент в книге. Поиск работает без интернета.';

  @override
  String get readerSearching => 'Ищем…';

  @override
  String get readerSearchNoResults => 'Совпадений нет';

  @override
  String get readerSearchNoResultsHint =>
      'Попробуйте другое слово или более короткую фразу.';

  @override
  String get readerSearchNoPdfText =>
      'В этом PDF нет текстового слоя для поиска. Текст на сканах и изображениях не распознаётся.';

  @override
  String get readerSearchError => 'Не удалось выполнить поиск по книге';

  @override
  String get readerSearchRetry => 'Повторить';

  @override
  String get readerSearchPrevious => 'Предыдущее совпадение';

  @override
  String get readerSearchNext => 'Следующее совпадение';

  @override
  String get readerSearchFinish => 'Завершить поиск';

  @override
  String get readerSearchReturn => 'Вернуться к чтению';

  @override
  String get readerSearchNavigationError =>
      'Не удалось открыть это место. Попробуйте ещё раз.';

  @override
  String readerSearchCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count совпадения',
      many: '$count совпадений',
      few: '$count совпадения',
      one: '$count совпадение',
      zero: 'Совпадений нет',
    );
    return '$_temp0';
  }

  @override
  String readerSearchPosition(int current, int total) {
    return '$current из $total';
  }

  @override
  String readerSearchPage(int number) {
    return 'Страница $number';
  }

  @override
  String readerSearchChapter(int number) {
    return 'Глава $number';
  }

  @override
  String get annaSessionOpenError =>
      'Не удалось открыть Anna’s Archive в браузере.';

  @override
  String get annotationsToolsSearch => 'Поиск по цитатам и заметкам';

  @override
  String get annotationsToolsHasNote => 'С заметкой';

  @override
  String get annotationsToolsClearFilters => 'Сбросить фильтры';

  @override
  String get annotationsToolsSelectVisible => 'Выбрать видимые';

  @override
  String get annotationsToolsDeselectVisible => 'Снять выбор видимых';

  @override
  String annotationsToolsSelected(String count) {
    return 'Выбрано: $count';
  }

  @override
  String get annotationsToolsExport => 'Экспорт';

  @override
  String get annotationsToolsNoMatches => 'Ничего не найдено';

  @override
  String get annotationsToolsNoMatchesHint =>
      'Измените запрос или сбросьте фильтры.';

  @override
  String get annotationsToolsSelectQuote => 'Выбрать цитату для экспорта';

  @override
  String get annotationsToolsCopyQuote => 'Скопировать цитату с источником';

  @override
  String annotationsToolsCopyError(String error) {
    return 'Не удалось скопировать цитату: $error';
  }

  @override
  String get annotationsToolsExportScope => 'Что экспортировать';

  @override
  String annotationsToolsAllSaved(String count) {
    return 'Все сохранённые ($count)';
  }

  @override
  String annotationsToolsVisible(String count) {
    return 'Видимые результаты ($count)';
  }

  @override
  String annotationsToolsSelectedVisible(String count) {
    return 'Выбранные видимые ($count)';
  }

  @override
  String get annotationsToolsPlainText => 'Обычный текст';

  @override
  String get annotationsToolsSourceTitle => 'Название';

  @override
  String get annotationsToolsSourceAuthor => 'Автор';

  @override
  String get annotationsToolsSourceFormat => 'Формат';

  @override
  String get annotationsToolsSourceId => 'ID книги в библиотеке';

  @override
  String get annotationsToolsSourceAdded => 'Книга добавлена (UTC)';

  @override
  String get annotationsToolsExportedAt => 'Экспортировано (UTC)';

  @override
  String get annotationsToolsNote => 'Заметка';

  @override
  String get annotationsToolsColor => 'Цвет';

  @override
  String get annotationsToolsCreatedAt => 'Аннотация создана (UTC)';

  @override
  String get annotationsToolsChapter => 'Глава (по порядку чтения)';

  @override
  String get annotationsToolsPage => 'Страница';

  @override
  String annotationsToolsSaved(String path) {
    return 'Аннотации сохранены: $path';
  }

  @override
  String annotationsToolsExportError(String error) {
    return 'Не удалось экспортировать аннотации: $error';
  }

  @override
  String get localSyncTitle => 'Локальная синхронизация';

  @override
  String get localSyncSettingsAction => 'QR-синхронизация';

  @override
  String get localSyncSettingsHint =>
      'Книги и данные чтения по локальной сети.';

  @override
  String get localSyncDescription =>
      'Подключите оба устройства к одной сети Wi-Fi или точке доступа. Не закрывайте Lira на обоих устройствах: книги, прогресс чтения, выделения, заметки и закладки передаются в обе стороны. Аккаунт и облако не нужны.';

  @override
  String get localSyncSecurity =>
      'Используйте доверенную локальную сеть. Приглашение — это секрет: передавайте его только своему устройству. Перед подтверждением сверьте запрашивающее устройство с тем, которое подключаете. Передача зашифрована. При выходе с этого экрана или сворачивании Lira сеанс останавливается.';

  @override
  String get localSyncMergePolicy =>
      'При конфликте изменений сохраняется версия с более поздним временем изменения. Удалённые выделения и закладки не восстанавливаются при объединении. Удаление книги действует только на текущем устройстве и не удаляет её на другом.';

  @override
  String get localSyncHost => 'Показать QR-код приглашения';

  @override
  String get localSyncNewSession => 'Создать новое приглашение';

  @override
  String get localSyncJoin => 'Подключиться к другому устройству';

  @override
  String get localSyncScan => 'Сканировать QR-код';

  @override
  String get localSyncScanHint =>
      'Наведите камеру на QR-код приглашения в Lira на другом устройстве.';

  @override
  String get localSyncCloseCamera => 'Закрыть камеру';

  @override
  String get localSyncCameraUnavailable =>
      'Камера недоступна или доступ запрещён. Закройте камеру и выберите изображение QR-кода или вставьте приглашение. Доступ к камере можно разрешить в настройках системы, затем повторить сканирование.';

  @override
  String get localSyncDesktopScanHint =>
      'На этой платформе сканирование камерой недоступно. Выберите изображение QR-кода приглашения или вставьте приглашение ниже.';

  @override
  String get localSyncImportImage => 'Прочитать QR-код из изображения';

  @override
  String get localSyncImportingImage => 'Чтение изображения QR-кода…';

  @override
  String get localSyncInvitation => 'Вставьте приглашение';

  @override
  String get localSyncConnect => 'Подключиться по приглашению';

  @override
  String get localSyncShowQrHint =>
      'Отсканируйте этот код на другом устройстве, затем подтвердите его запрос здесь. Приглашение действует пять минут. Для нового кода создайте новый сеанс.';

  @override
  String get localSyncQrLabel =>
      'Секретный QR-код приглашения к локальной синхронизации';

  @override
  String get localSyncCopyInvitation => 'Скопировать приглашение';

  @override
  String get localSyncCopied => 'Приглашение скопировано';

  @override
  String get localSyncIdle => 'Можно начать сеанс';

  @override
  String get localSyncPreparing => 'Подготовка локальной синхронизации…';

  @override
  String get localSyncHosting => 'Ожидание другого устройства';

  @override
  String get localSyncConnecting => 'Подключение к другому устройству…';

  @override
  String get localSyncWaitingApproval =>
      'Ожидание подтверждения на другом устройстве…';

  @override
  String get localSyncApproveTitle => 'Устройство запрашивает синхронизацию';

  @override
  String get localSyncApproveHint =>
      'Подтверждайте запрос, только если это ваше устройство и вы только что отсканировали или ввели это приглашение. После подтверждения вся библиотека и аннотации передаются в обе стороны.';

  @override
  String get localSyncApprove => 'Подтвердить и синхронизировать';

  @override
  String get localSyncReject => 'Отклонить запрос';

  @override
  String localSyncPeer(String name) {
    return 'Другое устройство: $name';
  }

  @override
  String get localSyncTransferring =>
      'Обмен библиотекой и аннотациями… Не закрывайте оба устройства.';

  @override
  String get localSyncComplete => 'Синхронизация завершена';

  @override
  String localSyncResult(
    int books,
    int progress,
    int highlights,
    int bookmarks,
  ) {
    return 'Изменения на этом устройстве: получено книг — $books; прогресс чтения — $progress; выделения и заметки — $highlights; закладки — $bookmarks.';
  }

  @override
  String get localSyncFailed => 'Сеанс завершён с ошибкой';

  @override
  String get localSyncStop => 'Остановить сеанс';

  @override
  String get localSyncTryAgain => 'Повторить';

  @override
  String get localSyncStoppedBackground =>
      'Сеанс остановлен, поскольку Lira была свёрнута. Создайте новое приглашение или подключитесь заново.';

  @override
  String get localSyncErrorInitialization =>
      'Не удалось открыть локальную библиотеку для синхронизации. Повторите попытку.';

  @override
  String get localSyncErrorInvalidInvitation =>
      'Это не действительное приглашение синхронизации Lira. Отсканируйте или вставьте новое приглашение с другого устройства.';

  @override
  String get localSyncErrorNoLocalAddress =>
      'Локальный сетевой адрес недоступен. Подключитесь к Wi-Fi или точке доступа, затем начните новый сеанс.';

  @override
  String get localSyncErrorExpired =>
      'Срок действия приглашения истёк. Покажите новое приглашение на другом устройстве и подключитесь заново.';

  @override
  String get localSyncErrorRejected =>
      'Другое устройство отклонило запрос. Для повторной попытки начните новый сеанс.';

  @override
  String get localSyncErrorUnauthorized =>
      'Не удалось подтвердить подлинность сеанса. Используйте новое приглашение и подтверждайте только своё устройство.';

  @override
  String get localSyncErrorConnection =>
      'Не удалось связаться с другим устройством. Проверьте, что оба устройства находятся в одной локальной сети, Lira открыта и доступ к локальной сети разрешён брандмауэром. Затем начните новый сеанс.';

  @override
  String get localSyncErrorTransfer =>
      'Не удалось завершить передачу. Часть проверенных изменений уже могла сохраниться. Проверьте соединение и свободное место, затем начните новый сеанс: уже полученные изменения будут объединены.';

  @override
  String get localSyncErrorCancelled =>
      'Сеанс отменён. Для повторной попытки создайте новое приглашение или подключитесь заново.';

  @override
  String get localSyncErrorImage =>
      'Не удалось прочитать QR-код приглашения Lira на изображении. Выберите чёткое изображение PNG, JPEG, BMP или WebP размером до 20 МБ либо вставьте приглашение.';

  @override
  String get localSyncQrImageType => 'Изображение QR-кода';

  @override
  String get localSyncDetails => 'Безопасность и правила объединения';

  @override
  String get localSyncErrorClipboard =>
      'Не удалось скопировать приглашение. Отсканируйте QR-код с экрана.';

  @override
  String get localAccessTitle => 'Чтение без аккаунта';

  @override
  String get localAccessDescription =>
      'Книги и данные чтения хранятся на этом устройстве. Локальная QR-синхронизация позволяет обмениваться библиотекой с другим устройством без аккаунта.';

  @override
  String get localAccessContinue => 'Открыть библиотеку';

  @override
  String get localAccessError =>
      'Не удалось сохранить локальный доступ. Повторите попытку.';

  @override
  String get bookAuthorUnknown => 'Автор не указан';

  @override
  String get searchFailedDescription =>
      'Не удалось выполнить поиск книг. Повторите попытку или проверьте доступ к источнику.';

  @override
  String searchSourceUnavailable(String source) {
    return 'Источник $source недоступен';
  }

  @override
  String get searchTechnicalDetails => 'Технические сведения';

  @override
  String get searchDownloadFailed => 'Не удалось скачать книгу';

  @override
  String get localProfileTitle => 'Локальная библиотека';

  @override
  String get localProfileHint =>
      'Книги и данные чтения хранятся на этом устройстве.';

  @override
  String proxyAppliedEndpoint(String host, int port) {
    return 'Применено: $host:$port';
  }

  @override
  String get proxyHostRequired => 'Укажите адрес прокси';

  @override
  String get proxyPortInvalid => 'Укажите порт от 1 до 65535';

  @override
  String get proxyTitle => 'Прокси SOCKS5';

  @override
  String proxySavedEndpoint(String host, int port) {
    return 'Выключен · Сохранён: $host:$port';
  }

  @override
  String get proxyHostInvalid => 'Укажите имя хоста или IP-адрес без URL';

  @override
  String get proxyDraftHint =>
      'Проверка обращается только к Open Library. Сохранение не включает прокси.';

  @override
  String get proxyUsername => 'Имя пользователя (необязательно)';

  @override
  String get proxyPassword => 'Пароль (необязательно)';

  @override
  String get proxyAuthenticationHint =>
      'Оставьте оба поля пустыми для подключения без авторизации. SOCKS5 передаёт имя пользователя и пароль прокси-серверу без шифрования.';

  @override
  String get proxyCredentialsInvalid =>
      'Укажите имя пользователя и пароль длиной от 1 до 255 байт UTF-8 каждый или оставьте оба поля пустыми';

  @override
  String get proxyCredentialsUnavailable =>
      'Не удалось прочитать сохранённые данные авторизации прокси. Введите их заново или явно выберите подключение без авторизации.';

  @override
  String get proxyUseWithoutAuthentication => 'Удалить сохранённую авторизацию';

  @override
  String get proxyCheckAction => 'Проверить подключение';

  @override
  String get proxyCheckInProgress =>
      'Проверяем Open Library через этот прокси…';

  @override
  String get proxyCheckConnected => 'Open Library доступна через этот прокси';

  @override
  String get proxyCheckTimedOut => 'Время проверки соединения истекло';

  @override
  String get proxyCheckProxyUnavailable =>
      'Не удалось открыть соединение через прокси SOCKS5';

  @override
  String get proxyCheckAuthenticationFailed =>
      'Ошибка авторизации на прокси или требуется имя пользователя и пароль';

  @override
  String get proxyCheckServiceUnavailable =>
      'Прокси доступен, но Open Library недоступна';

  @override
  String get proxySaving => 'Сохраняем настройки прокси…';

  @override
  String get proxySaved => 'Настройки прокси сохранены';

  @override
  String get proxySaveFailed => 'Не удалось сохранить настройки прокси';

  @override
  String get zLibraryLoginError =>
      'Не удалось войти в Z-Library. Проверьте учётные данные и доступность источника.';

  @override
  String get zLibraryLoginErrorDetails => 'Технические подробности';

  @override
  String get openExternalBookError =>
      'Не удалось открыть выбранный файл книги.';

  @override
  String get bookStatusLabel => 'Статус чтения';

  @override
  String get bookStatusUnread => 'Не начата';

  @override
  String get bookStatusPlanned => 'В планах';

  @override
  String get bookStatusReading => 'Читаю';

  @override
  String get bookStatusOnHold => 'Отложено';

  @override
  String get bookStatusCompleted => 'Прочитано';

  @override
  String get bookStatusDropped => 'Брошено';

  @override
  String get bookStatusAndLists => 'Статус и списки';

  @override
  String get bookStatusSaveError => 'Не удалось обновить статус чтения.';

  @override
  String get bookListsTitle => 'Списки';

  @override
  String get bookListsEmpty =>
      'Списков пока нет. Создайте свой, чтобы собирать подборки книг.';

  @override
  String get bookAddToList => 'Добавить в список';

  @override
  String get bookCreateList => 'Новый список';

  @override
  String get bookCreateListHint => 'Название списка';

  @override
  String get bookListRename => 'Переименовать список';

  @override
  String get bookListDelete => 'Удалить список';

  @override
  String bookListDeleteConfirm(String name) {
    return 'Удалить список «$name»? Книги останутся в библиотеке.';
  }

  @override
  String get bookListSaveError => 'Не удалось обновить списки.';

  @override
  String get bookListNameExists => 'Список с таким названием уже существует.';

  @override
  String get bookNotesAndBookmarks => 'Закладки и выделения';

  @override
  String bookBookmarksCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count закладки',
      many: '$count закладок',
      few: '$count закладки',
      one: '$count закладка',
      zero: 'Нет закладок',
    );
    return '$_temp0';
  }

  @override
  String bookHighlightsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count выделения',
      many: '$count выделений',
      few: '$count выделения',
      one: '$count выделение',
      zero: 'Нет выделений',
    );
    return '$_temp0';
  }

  @override
  String get bookNoAnnotationsHint =>
      'Закладки и выделения, сделанные во время чтения, появятся здесь.';

  @override
  String get libraryClearListFilter => 'Сбросить фильтр по списку';
}
