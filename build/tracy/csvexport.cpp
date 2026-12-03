// csvexport.cpp calls `std::floor` and `std::llround` with only <math.h>
// included, which libc++ does not take for <cmath>, so the build compiles
// it through this file, which includes <cmath> first.
#include <cmath>
#include "csvexport/src/csvexport.cpp"
