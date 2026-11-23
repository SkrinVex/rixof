/*
    This source file is part of Rigs of Rods
    For more information, see http://www.rigsofrods.org/

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include <cstdint>

typedef uint32_t BitMask_t;
typedef uint64_t BitMask64_t;

#define BITMASK( OFFSET )           ( 1u << ((OFFSET) - 1) )
#define BITMASK64( OFFSET )         ( BitMask64_t(1) << BitMask64_t((OFFSET) - 1) )

#define BITMASK_IS_0( VAR, FLAGS )  ( ((VAR) & (FLAGS)) == 0 )
#define BITMASK_IS_1( VAR, FLAGS )  ( ((VAR) & (FLAGS)) == (FLAGS) )

#define BITMASK_SET_0( VAR, FLAGS ) ( (VAR) &= ~ (FLAGS) )
#define BITMASK_SET_1( VAR, FLAGS ) ( (VAR) |= (FLAGS) )

inline void BITMASK_SET(BitMask_t& mask, BitMask_t flag, bool val)
{
    if (val) { BITMASK_SET_1(mask, flag); }
    else { BITMASK_SET_0(mask, flag); }
}
