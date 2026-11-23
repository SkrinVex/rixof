/*
    This source file is part of Rigs of Rods
    Copyright 2016 Fabian Killus

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "OgreMathCompat.h"

class Triangle
{
public:
    explicit Triangle(const Ogre::Vector3& a, const Ogre::Vector3& b, const Ogre::Vector3& c)
        : a{a}, b{b}, c{c}, u{a - c}, v{b - c}, m_initialized{false}
    {
    }

    Ogre::Vector3 normal() const
    {
        if (!m_initialized)
        {
            m_normal = u.crossProduct(v);
            m_normal.normalise();
            m_initialized = true;
        }
        return m_normal;
    }

    const Ogre::Vector3 a, b, c;
    const Ogre::Vector3 u, v;

private:
    mutable bool m_initialized;
    mutable Ogre::Vector3 m_normal;
};
