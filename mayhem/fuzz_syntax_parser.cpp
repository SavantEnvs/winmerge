// Fuzz WinMerge's syntax highlighters (Externals/crystaledit/editlib/parsers/*.cpp) through the
// public adapter WinMerge's editor uses: CrystalLineSyntaxParserFactory / CrystalLineSyntaxParser
// over an ITextBuffer, asking for every line in order (cookie state threads between lines).
//
// Input: byte 0 selects the LanguageId (mod SRC_MAX_ENTRY); the rest is the file text, decoded
// as UTF-8-ish: each byte becomes one tchar_t (wchar_t) code unit, lines split on '\n'.
#include "pch.h"
#include "CrystalLineSyntaxParser.h"
#include "ITextBuffer.h"
#include "TextDefinition.h"
#include <cstdint>
#include <cstddef>
#include <string>
#include <vector>

namespace {
class Buffer : public LangServices::ITextBuffer {
public:
  std::vector<std::basic_string<tchar_t>> lines;  // without EOL
  std::vector<int> eol;                           // EOL length per line
  int GetLineCount() const override { return static_cast<int>(lines.size()); }
  const tchar_t* GetLineChars(int i) const override { return lines[i].c_str(); }
  int GetLineLength(int i) const override { return static_cast<int>(lines[i].size()); }
  int GetFullLineLength(int i) const override { return static_cast<int>(lines[i].size()) + eol[i]; }
};
}  // namespace

extern "C" int LLVMFuzzerTestOneInput(const uint8_t* data, size_t size) {
  if (size < 1) return -1;
  const auto lang = static_cast<LangServices::LanguageId>(data[0] % LangServices::SRC_MAX_ENTRY);
  auto& factory = CrystalLineSyntaxParserFactory::GetInstance();
  if (!factory.IsSupported(lang)) return -1;

  Buffer buf;
  std::basic_string<tchar_t> cur;
  for (size_t i = 1; i < size; ++i) {
    if (data[i] == '\n') {
      buf.lines.push_back(cur);
      buf.eol.push_back(1);
      cur.clear();
    } else {
      cur.push_back(static_cast<tchar_t>(data[i]));
    }
  }
  buf.lines.push_back(cur);
  buf.eol.push_back(0);

  auto parser = factory.Create(lang);
  if (!parser) return -1;
  parser->SetTextBuffer(&buf);
  size_t blocks = 0;
  for (int i = 0; i < buf.GetLineCount(); ++i) {
    auto tb = parser->ParseLine(i);
    blocks += tb.size();
  }
  // Parse again from a middle line after an invalidation, like an edit in the editor does.
  parser->Invalidate();
  if (buf.GetLineCount() > 1) blocks += parser->ParseLine(buf.GetLineCount() / 2).size();
  parser->SetTextBuffer(nullptr);
  (void)blocks;
  return 0;
}
