// icoding shim — GNU libstdc++ 전용 <bits/stdc++.h>의 libc++용 대체.
// 코드트리/백준 등 온라인 저지 코드가 관례적으로 사용하므로 제공한다.
// (WASI에 없는 <thread>/<mutex>/<future> 계열은 제외)
#ifndef _ICODING_BITS_STDCXX_H
#define _ICODING_BITS_STDCXX_H

// C 표준 래퍼
#include <cassert>
#include <cctype>
#include <cfloat>
#include <climits>
#include <cmath>
#include <cstdarg>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>

// 입출력/문자열
#include <iostream>
#include <iomanip>
#include <sstream>
#include <fstream>
#include <string>

// 컨테이너
#include <array>
#include <bitset>
#include <deque>
#include <list>
#include <map>
#include <queue>
#include <set>
#include <stack>
#include <tuple>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

// 알고리즘/수치
#include <algorithm>
#include <functional>
#include <iterator>
#include <limits>
#include <memory>
#include <numeric>
#include <random>

#endif // _ICODING_BITS_STDCXX_H
