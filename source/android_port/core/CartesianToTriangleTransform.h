/*
    This source file is part of Rigs of Rods
    Copyright 2016 Fabian Killus

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "Triangle.h"
#include "OgreMathCompat.h"

class CartesianToTriangleTransform
{
public:
    struct TriangleCoord {
        const struct {
            Ogre::Real alpha, beta, gamma;
        } barycentric;
        const Ogre::Real distance;
    };

    explicit CartesianToTriangleTransform(const Triangle& triangle)
        : m_triangle{triangle}, m_initialized{false} {}

    TriangleCoord operator()(const Ogre::Vector3& p) const
    {
        if (!m_initialized)
        {
            InitMatrix();
            m_initialized = true;
        }
        const Ogre::Vector3 result = m_matrix * (p - m_triangle.c);
        return {{result[0], result[1], (1.0f - result[0] - result[1])}, result[2]};
    }

private:
    void InitMatrix() const
    {
        const Ogre::Vector3 u = m_triangle.u;
        const Ogre::Vector3 v = m_triangle.v;
        const Ogre::Vector3 n = m_triangle.normal();

        m_matrix = Ogre::Matrix3{
            u[0], v[0], n[0],
            u[1], v[1], n[1],
            u[2], v[2], n[2]
        }.Inverse();
    }

    const Triangle m_triangle;
    mutable bool m_initialized;
    mutable Ogre::Matrix3 m_matrix;
};
