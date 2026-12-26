// The three C libraries of the native text stack, translated together so
// that they share one set of types.
#include <fontconfig/fontconfig.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_OUTLINE_H
#include FT_COLOR_H
#include FT_STROKER_H
#include FT_MULTIPLE_MASTERS_H
#include FT_MODULE_H
#include FT_TRUETYPE_TABLES_H
#include <hb.h>
#include <hb-ot.h>
