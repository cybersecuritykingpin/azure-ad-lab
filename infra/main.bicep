// On-demand AD lab: one DC, optional Win11 Arm64 member VM.
// Every VM is Spot with Deallocate eviction. Only dc01 has a public IP,
// and the NSG allows RDP from one address.

param location string = resourceGroup().location

@description('Public IP allowed to RDP to dc01, in CIDR form, e.g. 203.0.113.7/32')
param rdpSourceCidr string

param adminUsername string = 'labadmin'

@secure()
param adminPassword string

@description('DNS servers for the VNet. Empty uses Azure DNS. Set to the DC IP after promotion.')
param vnetDnsServers array = []

@description('Create the Win11 Arm64 VM')
param deployArm bool = false

param x64Size string = 'Standard_D2as_v5'
param armSize string = 'Standard_D2ps_v6'

@description('Daily auto-shutdown time, HHmm')
param shutdownTime string = '1900'
param shutdownTimeZone string = 'US Mountain Standard Time'

var dcIp = '10.0.0.4'

var serverImage = {
  publisher: 'MicrosoftWindowsServer'
  offer: 'WindowsServer'
  sku: '2025-datacenter-smalldisk-g2'
  version: 'latest'
}

var armImage = {
  publisher: 'microsoftwindowsdesktop'
  offer: 'windows11preview-arm64'
  sku: 'win11-24h2-pro'
  version: 'latest'
}

var vms = concat([
  { name: 'dc01', size: x64Size, image: serverImage, staticIp: dcIp, publicIp: true, license: 'Windows_Server' }
], deployArm ? [
  { name: 'arm01', size: armSize, image: armImage, staticIp: '', publicIp: false, license: 'Windows_Client' }
] : [])

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-lab'
  location: location
  properties: {
    securityRules: [
      {
        name: 'allow-rdp-myip'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: rdpSourceCidr
          sourcePortRange: '*'
          destinationAddressPrefix: 'VirtualNetwork'
          destinationPortRange: '3389'
        }
      }
    ]
  }
}

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: 'vnet-lab'
  location: location
  properties: {
    addressSpace: { addressPrefixes: ['10.0.0.0/24'] }
    dhcpOptions: { dnsServers: vnetDnsServers }
    subnets: [
      {
        name: 'lab'
        properties: {
          addressPrefix: '10.0.0.0/24'
          networkSecurityGroup: { id: nsg.id }
        }
      }
    ]
  }
}

resource pip 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: 'pip-dc01'
  location: location
  sku: { name: 'Standard' }
  properties: { publicIPAllocationMethod: 'Static' }
}

resource nics 'Microsoft.Network/networkInterfaces@2024-05-01' = [for vm in vms: {
  name: 'nic-${vm.name}'
  location: location
  properties: {
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          subnet: { id: vnet.properties.subnets[0].id }
          privateIPAllocationMethod: empty(vm.staticIp) ? 'Dynamic' : 'Static'
          privateIPAddress: empty(vm.staticIp) ? null : vm.staticIp
          publicIPAddress: vm.publicIp ? { id: pip.id } : null
        }
      }
    ]
  }
}]

resource machines 'Microsoft.Compute/virtualMachines@2024-07-01' = [for (vm, i) in vms: {
  name: vm.name
  location: location
  properties: {
    hardwareProfile: { vmSize: vm.size }
    priority: 'Spot'
    evictionPolicy: 'Deallocate'
    billingProfile: { maxPrice: -1 }
    licenseType: vm.license
    securityProfile: {
      securityType: 'TrustedLaunch'
      uefiSettings: { secureBootEnabled: true, vTpmEnabled: true }
    }
    osProfile: {
      computerName: vm.name
      adminUsername: adminUsername
      adminPassword: adminPassword
      windowsConfiguration: {
        timeZone: shutdownTimeZone
        patchSettings: { patchMode: 'Manual' }
        enableAutomaticUpdates: false
      }
    }
    storageProfile: {
      imageReference: vm.image
      osDisk: {
        name: 'osdisk-${vm.name}'
        createOption: 'FromImage'
        deleteOption: 'Delete'
        managedDisk: { storageAccountType: 'StandardSSD_LRS' }
      }
    }
    networkProfile: {
      networkInterfaces: [{ id: nics[i].id, properties: { deleteOption: 'Delete' } }]
    }
    diagnosticsProfile: { bootDiagnostics: { enabled: true } }
  }
}]

resource shutdown 'Microsoft.DevTestLab/schedules@2018-09-15' = [for (vm, i) in vms: {
  name: 'shutdown-computevm-${vm.name}'
  location: location
  properties: {
    status: 'Enabled'
    taskType: 'ComputeVmShutdownTask'
    dailyRecurrence: { time: shutdownTime }
    timeZoneId: shutdownTimeZone
    targetResourceId: machines[i].id
    notificationSettings: { status: 'Disabled' }
  }
}]

output dcPublicIp string = pip.properties.ipAddress
output dcIp string = dcIp
