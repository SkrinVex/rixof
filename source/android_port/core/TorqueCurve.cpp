/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "TorqueCurve.h"

#include <fstream>
#include <sstream>

using namespace Ogre;
using namespace RoR;

const String TorqueCurve::customModel = "CustomModel";

TorqueCurve::TorqueCurve() : usedSpline(nullptr), usedModel("")
{
    initBuiltinDefault();
    setTorqueModel("default");
}

TorqueCurve::~TorqueCurve()
{
    splines.clear();
}

void TorqueCurve::initBuiltinDefault()
{
    // Matches resources/skeleton/config/torque_models.cfg default curve
    const char* defaultCfg =
        "default\n0,1.0\n1000,1.0\n10000,1.0\n"
        "diesel\n0,0\n1000,0.79\n1500,0.9\n2000,0.97\n2500,0.99\n3000,0.9\n3500,0.77\n";
    loadTorqueModelsFromText(defaultCfg);
}

Real TorqueCurve::getEngineTorque(Real rpm)
{
    if (!usedSpline)
        return 1.0f;
    if (usedSpline->getNumPoints() == 0)
        return 1.0f;
    if (usedSpline->getNumPoints() == 1)
        return usedSpline->getPoint(0).y;

    float minRPM = usedSpline->getPoint(0).x;
    float maxRPM = usedSpline->getPoint(usedSpline->getNumPoints() - 1).x;
    if (minRPM == maxRPM)
        return usedSpline->getPoint(0).y;

    float t = Math::Clamp((rpm - minRPM) / (maxRPM - minRPM), 0.0f, 1.0f);
    return usedSpline->interpolate(t).y;
}

int TorqueCurve::loadTorqueModelsFromText(const std::string& content)
{
    std::istringstream iss(content);
    String line;
    String currentModel;

    while (std::getline(iss, line))
    {
        StringUtil::trim(line);
        if (line.empty() || line[0] == ';')
            continue;

        StringVector args = StringUtil::split(line, ",");
        if (args.size() == 1)
        {
            currentModel = line;
            continue;
        }

        if (!currentModel.empty())
            processLine(args, currentModel);
    }
    return 0;
}

int TorqueCurve::loadTorqueModelsFromFile(const std::string& path)
{
    std::ifstream ifs(path);
    if (!ifs.is_open()) return 1;
    std::ostringstream oss;
    oss << ifs.rdbuf();
    return loadTorqueModelsFromText(oss.str());
}

int TorqueCurve::processLine(StringVector args, String model)
{
    if (args.size() == 1)
        return setTorqueModel(args[0]);

    if (args.size() != 2)
        return 1;

    float pointx = StringConverter::parseReal(args[0]);
    float pointy = StringConverter::parseReal(args[1]);
    Vector3 point(pointx, pointy, 0.0f);

    splines[model].addPoint(point);

    if (model == TorqueCurve::customModel)
        setTorqueModel(TorqueCurve::customModel);

    return 0;
}

bool TorqueCurve::CreateNewCurve(String const& name)
{
    if (splines.find(name) != splines.end())
        return false;

    splines[name] = SimpleSpline();
    if (name == TorqueCurve::customModel)
        setTorqueModel(TorqueCurve::customModel);
    return true;
}

int TorqueCurve::setTorqueModel(String name)
{
    StringUtil::trim(name);
    auto it = splines.find(name);
    if (it == splines.end())
        return 1;

    usedSpline = &it->second;
    usedModel = name;
    return 0;
}
