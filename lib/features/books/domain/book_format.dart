const _reflowableBookFormats = {'epub', 'fb2', 'fb2.zip'};
const _supportedBookFormats = {..._reflowableBookFormats, 'pdf'};

/// Formats backed by the flow-text reader and its stable text locators.
bool isReflowableBookFormat(String format) =>
    _reflowableBookFormats.contains(format.trim().toLowerCase());

bool isSupportedBookFormat(String format) =>
    _supportedBookFormats.contains(format.trim().toLowerCase());
