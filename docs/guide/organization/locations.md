# Locations and emergency addresses

A location is a street address where your phones are. When someone calls an emergency number, it tells the emergency service where to go.
Every organization should have at least one.

| | |
| --- | --- |
| **Who** | An organization's admin |
| **Where** | The organization's portal > **Locations** |

## Before you start

The platform admin must have [set up emergency calls](../platform/emergency-calls.md). Locations add the address, not the connection.

## Add your main address

1. Press **New location** and enter a name, such as `Main office`.
2. Tick **Default**. Every phone without another location is then here.
3. Enter the address as the emergency service should read it. The country is two letters, such as `GB`. Add the floor and room if they help to find you.
4. Choose a **Call-back number**: the number the emergency service should call back.
5. Press **Save**.

![A location](../images/location.webp)

## More than one office

Add a location for each, and enter the office's public IP address under **Office networks**. A phone that connects from there is at that location
for as long as it stays, also when someone brings it from another office.

You can also choose a location by hand, on an extension's page or on one device.

## Which location a call carries

The first of these that exists:

1. the office network the phone is connected from
2. the device's own location
3. its extension's location
4. the default location

## People who work from home

A phone at home would carry the office's address. Add a location for the home and choose it on the device. Users can also
set it themselves: **My extension > Devices > Where I am now**.

> [!WARNING]
> Q-PBX cannot know that a mobile app or a laptop has moved. Tell people to use their mobile phone's own network for emergency calls when
> they are away.

## Check that it works

1. The **Locations** page has no warning about extensions, devices or numbers without a location.
2. On an extension's page, each device shows where it is now, such as "Now at Main office (the default)".
