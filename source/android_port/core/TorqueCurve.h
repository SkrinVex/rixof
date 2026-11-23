/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "OgreMathCompat.h"
#include <map>
#include <string>

namespace RoR {

class TorqueCurve
{
public:
    static const Ogre::String customModel;

    TorqueCurve();
    ~TorqueCurve();

    Ogre::Real getEngineTorque(Ogre::Real rpm);
    int setTorqueModel(Ogre::String name);
    int processLine(Ogre::StringVector args, Ogre::String model);
    bool CreateNewCurve(Ogre::String const& name);
    int loadTorqueModelsFromText(const std::string& content);
    int loadTorqueModelsFromFile(const std::string& path);

    Ogre::String getTorqueModel() const { return usedModel; }
    Ogre::SimpleSpline* getUsedSpline() const { return usedSpline; }

private:
    void initBuiltinDefault();

    Ogre::SimpleSpline* usedSpline = nullptr;
    Ogre::String usedModel;
    std::map<Ogre::String, Ogre::SimpleSpline> splines;
};

} // namespace RoR
